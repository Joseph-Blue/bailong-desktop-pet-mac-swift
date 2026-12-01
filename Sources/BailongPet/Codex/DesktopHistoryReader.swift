import Foundation
import SQLite3

final class ReadDatabase {
    var db: OpaquePointer?
    init(_ path: String) throws {
        let result = sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,nil)
        guard result == SQLITE_OK else {let message = db.map{String(cString:sqlite3_errmsg($0))} ?? path; if let db {sqlite3_close(db)}; db = nil; throw PetFailure(message:message)}
        sqlite3_busy_timeout(db,150)
    }
    deinit {sqlite3_close(db)}
    func rows(_ sql: String, _ values: [String] = []) throws -> [[String:String]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&statement,nil) == SQLITE_OK else {throw PetFailure(message:String(cString:sqlite3_errmsg(db)))}
        defer {sqlite3_finalize(statement)}
        for (i,value) in values.enumerated() { _ = value.withCString{sqlite3_bind_text(statement,Int32(i+1),$0,-1,unsafeBitCast(-1,to:sqlite3_destructor_type.self))} }
        var result = [[String:String]]()
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE {break}
            guard step == SQLITE_ROW else {throw PetFailure(message:String(cString:sqlite3_errmsg(db)))}
            var row = [String:String]()
            for index in 0..<sqlite3_column_count(statement) {
                if let value = sqlite3_column_text(statement,index) { row[String(cString:sqlite3_column_name(statement,index))] = String(cString:value) }
            }
            result.append(row)
        }
        return result
    }
}
enum DesktopHistoryReader {
    struct UsageResult {
        var usage:TokenUsage?
        var error:String?
    }
    static func tokenUsages(thread:String,turns:[String]) throws -> [String:UsageResult] {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        guard let row = try state.rows("SELECT rollout_path FROM threads WHERE id=?",[thread]).first else {return [:]}
        let path = row["rollout_path"] ?? ""
        let pattern = try NSRegularExpression(pattern:"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        let actual = pattern.matches(in:path,range:NSRange(path.startIndex...,in:path)).last
            .flatMap {Range($0.range,in:path)}.map {String(path[$0])} ?? thread
        let history = try ReadDatabase(root+"/thread_history_1.sqlite")
        var result = [String:UsageResult]()
        for turn in turns.prefix(HistoryPageWindow.size) {
            guard let record = try history.rows("SELECT status,rollout_byte_offset,rollout_end_byte_offset FROM thread_turns WHERE thread_id=? AND turn_id=?",[actual,turn]).first,
                  !activeStatuses.contains(record["status"] ?? "") else {continue}
            do {
                result[turn] = UsageResult(usage:try TurnTokenReader.read(path:path,turn:turn,
                    start:record["rollout_byte_offset"].flatMap(UInt64.init),end:record["rollout_end_byte_offset"].flatMap(UInt64.init)))
            } catch {result[turn] = UsageResult(error:error.localizedDescription)}
        }
        return result
    }
    // 接收卡片只读本轮首条普通用户消息；问卷回执整条排除，不取答案或图片数据。
    // SQL 限制输出长度，避免把超长输入载入持续刷新的任务投影。
    static func receivedText(_ history:ReadDatabase,thread:String,turn:String) throws -> String? {
        try userMessages(history,thread:thread,turn:turn).first?.text
    }
    private static func userMessages(_ history:ReadDatabase,thread:String,turn:String,recent:Bool = false) throws -> [PublicUserMessage] {
        let rows = try history.rows("""
            WITH input AS (SELECT json_extract(item.item_json,'$.id') message_id,item.rollout_ordinal ordinal,
                replace(ltrim(COALESCE((SELECT group_concat(json_extract(part.value,'$.text'),char(10)||char(10))
                FROM json_each(item.item_json,'$.content') part
                WHERE json_extract(part.value,'$.type') IN ('text','inputText','input_text')
                  AND json_type(part.value,'$.text')='text'),json_extract(item.item_json,'$.text'),''),char(9)||char(10)||char(13)||' '),char(13)||char(10),char(10)) text,
                (SELECT count(*) FROM json_each(item.item_json,'$.content') part
                    WHERE json_extract(part.value,'$.type') IN ('image','inputImage','input_image','localImage')) images,
                (SELECT count(*) FROM json_each(item.item_json,'$.content') part
                    WHERE json_extract(part.value,'$.type') IN ('file','inputFile','input_file')) files
            FROM thread_items item
            WHERE item.thread_id=? AND item.turn_id=? AND item.item_type='userMessage'
              AND NOT EXISTS (SELECT 1 FROM json_each(item.item_json,'$.content') part
                WHERE ltrim(json_extract(part.value,'$.text'),char(9)||char(10)||char(13)||' ') LIKE '<send_user_message_question_reply>%')
              AND COALESCE(ltrim(json_extract(item.item_json,'$.text'),char(9)||char(10)||char(13)||' '),'') NOT LIKE '<send_user_message_question_reply>%'
            ORDER BY item.rollout_ordinal \(recent ? "DESC" : "ASC") LIMIT \(recent ? 20 : 1))
            SELECT message_id,substr(text,1,8193) text,images,files,
                CASE WHEN text LIKE '# Files mentioned by the user:%'
                    AND instr(text,char(10)||'## My request:'||char(10))>0
                THEN substr(text,instr(text,char(10)||'## My request:'||char(10))+length(char(10)||'## My request:'||char(10)),8193) END request_text
            FROM input ORDER BY ordinal
            """,[thread,turn])
        return rows.compactMap {row in
            guard let text = row["text"] else {return nil}
            return PublicUserMessage(id:row["message_id"] ?? "",text:UserInputText.display(text,request:row["request_text"],images:Int(row["images"] ?? "0") ?? 0,files:Int(row["files"] ?? "0") ?? 0,limitBody:true))
        }
    }
    // 会话存在性与显示名称无关；内置对话的 name 可以尚未生成。
    static func userInputs(thread:String,turns:[String]) throws -> [String:String] {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        guard let row = try state.rows("SELECT rollout_path FROM threads WHERE id=?",[thread]).first else {return [:]}
        let path = row["rollout_path"] ?? ""
        let pattern = try NSRegularExpression(pattern:"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        let actual = pattern.matches(in:path,range:NSRange(path.startIndex...,in:path)).last
            .flatMap {Range($0.range,in:path)}.map {String(path[$0])} ?? thread
        let history = try ReadDatabase(root+"/thread_history_1.sqlite")
        var result = [String:String]()
        for turn in turns.prefix(HistoryPageWindow.size) {
            if let text = try receivedText(history,thread:actual,turn:turn),!text.isEmpty {result[turn] = text}
        }
        return result
    }
    static func containsThread(_ id:String) throws -> Bool {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        return try !state.rows("SELECT id FROM threads WHERE id=? LIMIT 1",[id]).isEmpty
    }
    static func createdInDesktop(_ id:String,store:URL) throws -> Bool {
        let state = try ReadDatabase(store.appendingPathComponent("state_5.sqlite").path)
        return try !state.rows("SELECT 1 FROM threads WHERE id=? AND archived=0 AND originator='Codex Desktop'",[id]).isEmpty
    }
    // 使用桌面端名称，未命名时取原始标题；重名会话无法按名称核对。
    static func uniqueDesktopName(_ id:String) throws -> String? {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let db = try ReadDatabase(root+"/state_5.sqlite")
        let rows = try db.rows("""
            WITH target AS (SELECT id, COALESCE(NULLIF(name,''),title) AS name FROM threads WHERE id=? AND archived=0)
            SELECT name FROM target WHERE name<>'' AND NOT EXISTS (
                SELECT 1 FROM threads other WHERE other.id<>target.id AND COALESCE(NULLIF(other.name,''),other.title)=target.name
            )
            """,[id])
        return rows.first?["name"]
    }
    static func recordedReasoningEffort(thread:String,model:String) throws -> String? {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        // 只用原会话、相同模型的记录补充缺失值，不借用全局默认值或其他会话。
        return try state.rows("SELECT reasoning_effort FROM threads WHERE id=? AND model=?",[thread,model]).first?["reasoning_effort"]
    }
    @discardableResult
    static func requireReplyConversation(_ thread:String,previousTurn:String,requiredMode:DesktopReply.Mode?) throws -> DesktopReply.Mode {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        guard let row = try state.rows("SELECT id,rollout_path FROM threads WHERE id=? AND archived=0",[thread]).first else {
            throw PetFailure(message:L10n.text(.conversation,"desktopHistoryReader.requireReplyConversation.message"))
        }
        let path = row["rollout_path"] ?? ""
        let pattern = try NSRegularExpression(pattern:"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        let actual = pattern.matches(in:path,range:NSRange(path.startIndex...,in:path)).last
            .flatMap {Range($0.range,in:path)}.map {String(path[$0])} ?? thread
        let history = try ReadDatabase(root+"/thread_history_1.sqlite")
        let turns = try history.rows("SELECT turn_id,status FROM thread_turns WHERE thread_id=? ORDER BY started_at DESC LIMIT 1",[actual])
        guard let latest = turns.first,latest["turn_id"] == previousTurn,
              let mode = DesktopReply.mode(for:latest["status"] ?? "",includingWaiting:requiredMode == nil),
              requiredMode == nil || requiredMode == mode else {
            throw PetFailure(message:L10n.text(.conversation,"desktopHistoryReader.requireReplyConversation.message.2"))
        }
        return mode
    }
    static func readTitles(_ ids:[String]) throws -> [String:String] {
        guard !ids.isEmpty else {return [:]}
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite")
        var titles = [String:String]()
        for start in stride(from:0,to:ids.count,by:400) {
            let batch = Array(ids[start..<min(ids.count,start+400)])
            let placeholders = Array(repeating:"?",count:batch.count).joined(separator:",")
            for row in try state.rows("SELECT id,name AS title FROM threads WHERE id IN ("+placeholders+")",batch) {
                if let id = row["id"],let title = row["title"] {titles[id] = title}
            }
        }
        return titles
    }
    static func read(excluded: Set<String>, watched: [PublicSnapshot], additionalThreads:Set<String> = []) throws -> [PublicSnapshot] {
        let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
        let state = try ReadDatabase(root+"/state_5.sqlite"), history = try ReadDatabase(root+"/thread_history_1.sqlite")
        let hasCreatorAccount = try !state.rows("SELECT name FROM pragma_table_info('threads') WHERE name='creator_account_id'").isEmpty
        let chatGPTOrigin = hasCreatorAccount ? "(model_provider='openai' AND NULLIF(creator_account_id,'') IS NOT NULL)" : "0"
        let threadQuery = "SELECT id,rollout_path,COALESCE(NULLIF(TRIM(name),''),title) AS title,cwd,history_mode,model_provider,\(chatGPTOrigin) AS chatgpt_origin FROM threads"
        var threads = try state.rows(threadQuery+" WHERE archived=0 AND updated_at>=? AND (thread_source='user' OR thread_source IS NULL) AND (source IS NULL OR source NOT LIKE '%subagent%') ORDER BY updated_at DESC LIMIT 40",[String(Int(Date().timeIntervalSince1970)-86400)])
        for logical in Set(watched.map{$0.logical}).union(additionalThreads) where !threads.contains(where:{$0["id"] == logical}) {
            threads += try state.rows(threadQuery+" WHERE id=?",[logical])
        }
        let pattern = try NSRegularExpression(pattern:"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        var result = [PublicSnapshot]()
        for thread in threads {
            let logical = thread["id"]!, path = thread["rollout_path"] ?? ""
            let match = pattern.matches(in:path,range:NSRange(path.startIndex...,in:path)).last
            let actual = match.flatMap{Range($0.range,in:path)}.map{String(path[$0])} ?? logical
            if excluded.contains(logical) || excluded.contains(actual) {continue}
            var turns = try history.rows("SELECT turn_id,status,error_json,started_at,completed_at,rollout_byte_offset,rollout_end_byte_offset FROM thread_turns WHERE thread_id=? ORDER BY started_at DESC LIMIT 3",[actual])
            let latestTurn = turns.first?["turn_id"]
            for old in watched where old.actual == actual && !turns.contains(where:{$0["turn_id"] == old.turn}) {
                turns += try history.rows("SELECT turn_id,status,error_json,started_at,completed_at,rollout_byte_offset,rollout_end_byte_offset FROM thread_turns WHERE thread_id=? AND turn_id=?",[actual,old.turn])
            }
            // 回答会写入后续 userMessage；跨轮次只取问题 ID，不读取答案正文。
            let answeredRows = try history.rows("""
                SELECT DISTINCT json_extract(reply.value,'$.questionItemId') question_id
                FROM thread_items item, json_each(item.item_json,'$.content') part,
                json_each(CASE WHEN json_extract(part.value,'$.text') LIKE '<send_user_message_question_reply>%'
                    AND json_valid(replace(replace(json_extract(part.value,'$.text'),'<send_user_message_question_reply>',''),'</send_user_message_question_reply>',''))
                    THEN replace(replace(json_extract(part.value,'$.text'),'<send_user_message_question_reply>',''),'</send_user_message_question_reply>','') ELSE '[]' END) reply
                WHERE item.thread_id=? AND item.item_type='userMessage' AND json_type(reply.value,'$.questionItemId')='text'
                """,[actual])
            let answeredIDs = Set(answeredRows.compactMap {$0["question_id"]})
            for turn in turns {
                // 工具中间失败由原 Codex 对话处理；这里只观察公开消息、进展和待处理状态。
                // 只取公开摘要与操作元数据，不读取 reasoning.content、工具 arguments 或输出。
                let items = try history.rows("""
                SELECT item_type,json_extract(item_json,'$.id') item_id,json_extract(item_json,'$.phase') phase,
                CASE WHEN item_type='agentMessage' AND NOT EXISTS (SELECT 1 FROM json_each(item_json,'$.questions') q WHERE json_extract(q.value,'$.isSecret')=1)
                    THEN json_extract(item_json,'$.text') END text,
                json_extract(item_json,'$.status') status,json_extract(item_json,'$.questions') questions,
                json_extract(item_json,'$.completed') completed,json_extract(item_json,'$.completedAtMs') completed_at_ms,
                CASE WHEN item_type='dynamicToolCall' THEN json_extract(item_json,'$.success') END success,
                CASE WHEN item_type='plan' THEN substr(json_extract(item_json,'$.text'),1,8192) END plan_text,
                CASE WHEN item_type='webSearch' THEN json_extract(item_json,'$.action') END web_action,
                json_extract(item_json,'$.reason') reason,
                CASE WHEN item_type='commandExecution' THEN json_extract(item_json,'$.command') END command,
                CASE WHEN item_type='commandExecution' THEN json_extract(item_json,'$.commandActions') END command_actions,
                CASE WHEN item_type='fileChange' THEN (SELECT json_group_array(json_object('path',json_extract(value,'$.path')))
                    FROM json_each(item_json,'$.changes')) END changes,
                CASE WHEN item_type='webSearch' THEN json_extract(item_json,'$.query') END query,
                CASE WHEN item_type='reasoning' THEN json_extract(item_json,'$.summary') END summary,
                CASE WHEN item_type IN ('mcpToolCall','dynamicToolCall','collabAgentToolCall','collabToolCall') THEN json_extract(item_json,'$.tool') END tool,
                CASE WHEN item_type='mcpToolCall' THEN json_extract(item_json,'$.server') END server,
                CASE WHEN item_type='dynamicToolCall' THEN json_extract(item_json,'$.namespace') END namespace,
                CASE WHEN item_type='imageGeneration' THEN json_extract(item_json,'$.savedPath') END saved_path
                FROM thread_items WHERE thread_id=? AND turn_id=? AND item_type IN
                ('agentMessage','userMessage','reasoning','commandExecution','fileChange','mcpToolCall','dynamicToolCall','webSearch','imageGeneration','imageView','contextCompaction','plan','collabAgentToolCall','collabToolCall','enteredReviewMode','exitedReviewMode','sleep')
                ORDER BY rollout_ordinal DESC LIMIT 200
                """,[actual,turn["turn_id"]!]).reversed()
                var messages = [String](), final = "", alert = ""
                var agentMessages = [PublicAgentMessage]()
                var activity:TaskActivity?
                var activityItems = [[String:Any]]()
                var questions = [[String:Any]](), approval:TaskAttention?, hasSensitiveInput = false, hasSensitiveQuestion = false
                for item in items {
                    if item["item_type"] == "userMessage" {
                        // 用户插话是客户端工具组边界，只保留类型，不把正文放入进展。
                        activityItems.append(["type":"userMessage"]); continue
                    }
                    var progress:[String:Any] = ["type":item["item_type"] ?? ""]
                    for key in ["status","tool","server","namespace","command","query"] {if let value = item[key],value != "null" {progress[key] = value}}
                    if let text = item["plan_text"],text != "null" {progress["text"] = text}
                    if let value = item["success"],value != "null" {progress["success"] = value == "1"}
                    if Double(item["completed_at_ms"] ?? "") != nil {progress["completed"] = true}
                    else if let completed = item["completed"],completed == "0" || completed == "1" {progress["completed"] = completed == "1"}
                    for (column,field) in [("summary","summary"),("command_actions","commandActions"),("changes","changes"),("web_action","action")] {
                        if let raw = item[column],raw != "null" {progress[field] = try JSONSerialization.jsonObject(with:Data(raw.utf8))}
                    }
                    activityItems.append(progress)
                    if let raw = item["questions"], raw != "null", let incoming = try JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [[String:Any]] {
                        for (index,var question) in incoming.enumerated() {
                            if let itemID = item["item_id"] {
                                let id = try JSONSerialization.data(withJSONObject:["request_user_input_async",itemID,index])
                                question["id"] = String(decoding:id,as:UTF8.self)
                            }
                            let secret = question["isSecret"] as? Bool == true
                            hasSensitiveQuestion = hasSensitiveQuestion || secret
                            if answeredIDs.contains(question["id"] as? String ?? "") {hasSensitiveInput = hasSensitiveInput || secret}
                            else {questions.append(question)}
                        }
                    }
                    if item["item_type"] == "agentMessage" {
                        if let text = item["text"], !text.isEmpty {
                            if let id = item["item_id"],item["phase"] == nil || ["commentary","final_answer","final"].contains(item["phase"]!) {
                                agentMessages.append(.init(id:id,text:text,isFinal:["final_answer","final"].contains(item["phase"] ?? "")))
                            }
                            if ["final_answer","final"].contains(item["phase"] ?? "") {final = text}
                            else if item["phase"] == nil || item["phase"] == "commentary" {messages.append(text)}
                        }
                    } else if item["item_type"] == "imageGeneration",
                              let link = GeneratedImageLink.markdown(status:item["status"],savedPath:item["saved_path"]) {
                        messages.append(link)
                        if let id = item["item_id"] {agentMessages.append(.init(id:id,text:link,isFinal:false,isImage:true))}
                    } else if ["waitingForApproval","requiresApproval"].contains(item["status"] ?? "") {
                        approval = .approval(fileChange:item["item_type"] == "fileChange",reason:item["reason"])
                    } else if item["status"] == "waitingForInput", questions.isEmpty {
                        questions.append(["title":L10n.text(.conversation,"desktopHistoryReader.read.text")])
                    }
                }
                var attention:TaskAttention?
                if let approval {attention = approval}
                else if let secret = questions.first(where:{$0["isSecret"] as? Bool == true}) {attention = .question(secret)}
                else if !questions.isEmpty {attention = TaskAttention(kind:.answer,body:questions.map {TaskAttention.question($0).body}.joined(separator:"\n\n"),questions:questions.flatMap {TaskAttention.question($0).questions})}
                else if turn["status"] == "waitingForApproval" {attention = .approval(fileChange:false,reason:nil)}
                else if turn["status"] == "waitingForInput" {attention = TaskAttention(kind:.answer,body:L10n.text(.conversation,"desktopHistoryReader.read.text"))}
                activity = TaskActivity.current(items:activityItems)
                if !activeStatuses.contains(turn["status"] ?? "") {attention = nil; activity = nil}
                let step = activity?.text ?? ""
                alert = attention?.body ?? ""
                result.append(PublicSnapshot(logical:logical,actual:actual,turn:turn["turn_id"]!,title:thread["title"] ?? L10n.text(.conversation,"desktopHistoryReader.read.text.2"),cwd:thread["cwd"] ?? NSHomeDirectory(),historyMode:thread["history_mode"] ?? "legacy",status:attention?.kind.status ?? turn["status"]!,started:Double(turn["started_at"] ?? "0") ?? 0,messages:messages.joined(separator:"\n\n"),final:final,alert:alert,step:step,error:turn["error_json"] ?? "",completed:Double(turn["completed_at"] ?? ""),attention:attention,hasSensitiveInput:hasSensitiveInput,hasSensitiveQuestion:hasSensitiveQuestion,modelProvider:thread["model_provider"]))
                result[result.count-1].agentMessages = agentMessages
                result[result.count-1].createdWithChatGPT = thread["chatgpt_origin"] == "1"
                if !activeStatuses.contains(turn["status"] ?? "") {
                    do {
                        result[result.count-1].tokenUsage = try TurnTokenReader.read(path:path,turn:turn["turn_id"]!,
                            start:turn["rollout_byte_offset"].flatMap(UInt64.init),end:turn["rollout_end_byte_offset"].flatMap(UInt64.init))
                    } catch {result[result.count-1].tokenUsageError = error.localizedDescription}
                }
                // 修改摘要读取完整轮次，不受上方近期 200 条进展／消息窗口限制。
                let edits = try history.rows("SELECT json_extract(item_json,'$.changes') changes FROM thread_items WHERE thread_id=? AND turn_id=? AND item_type='fileChange' AND json_extract(item_json,'$.status')='completed' ORDER BY rollout_ordinal",[actual,turn["turn_id"]!])
                var fileEdits = [FileEditSummary](), patchBudget = FileEditSummary.patchBudget
                for edit in edits {
                    if let raw = edit["changes"],raw != "null" {
                        let changes = try JSONSerialization.jsonObject(with:Data(raw.utf8))
                        let summaries = FileEditSummary.read(["type":"fileChange","status":"completed","changes":changes],patchBudget:patchBudget)
                        patchBudget -= summaries.reduce(0) {$0+$1.patchBytes}
                        fileEdits += summaries
                    }
                }
                result[result.count-1].fileEdits = FileEditSummary.merged(fileEdits)
                result[result.count-1].activity = activity
                result[result.count-1].isLatest = turn["turn_id"] == latestTurn
                // 已结束轮次也需要用户输入；沿用现有有界轮次扫描，不扩大历史读取范围。
                let initialInput = try userMessages(history,thread:actual,turn:turn["turn_id"]!).first
                result[result.count-1].receivedText = initialInput?.text
                if turn["turn_id"] == latestTurn && (activeStatuses.contains(turn["status"] ?? "") || watched.contains(where:{$0.key == actual+":"+turn["turn_id"]!})) {
                    result[result.count-1].steeringMessages = try userMessages(history,thread:actual,turn:turn["turn_id"]!,recent:true)
                        .filter {!$0.id.isEmpty && $0.id != initialInput?.id && !$0.text.isEmpty && !$0.text.hasPrefix("<external_codex_apps_")}
                }
            }
        }
        return result.sorted{$0.started < $1.started}
    }
}
