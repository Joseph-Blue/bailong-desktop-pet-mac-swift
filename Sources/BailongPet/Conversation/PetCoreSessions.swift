import AppKit

// Rust 拥有 Hook 和独立会话的连接，窗口只持有当前连接签发的请求。
final class PetCoreSessions {
    static var binary: URL {
        (Bundle.main.executableURL ?? URL(fileURLWithPath:CommandLine.arguments[0]))
            .deletingLastPathComponent().appendingPathComponent("codex-pet-core")
    }
    static var installer: URL {
        Bundle.main.bundleURL.pathExtension == "app"
            ? Paths.resources.appendingPathComponent("install-hooks.py")
            : Paths.project.appendingPathComponent("codex-pet/install-hooks.py")
    }
    final class ModelDetails {
        var requestedAt: Date?
        var fetching = false
        var owner: DesktopReply.Settings?
    }
    struct Route {
        let pipe: CorePipe, thread: String, turn: String?
        let active: Bool, sidecar: Bool, writable: Bool
        var model: PetCoreModel?
        let changes: TurnFileChanges
        var details: ModelDetails
    }
    private struct Submission {
        let pipe: CorePipe, request: String, key: String, text: String, entry: ChatEntry
        let turn: String?, supplement: Bool
    }
    private struct Card {
        let pipe: CorePipe, thread: String, turn: Any, id: String
        var key: String {pipe.id.uuidString + ":" + id}
    }
    private unowned let chat: ChatController
    private var pipes = [UUID:CorePipe]()
    private var hub: CorePipe?
    private var enabled = false
    private var routes = [String:Route]()
    private var submissions = [String:Submission]()
    private var reopening = [UUID:(Conversation,String,ChatEntry)]()
    private var opening = Set<UUID>()
    private var errors = [UUID:String]()
    private var notes = [String:String]()
    private var cards = [String:Card]()
    private var answers = [String:(Card,(Error?) -> Void)]()
    init(chat: ChatController) {self.chat = chat}

    func configure(retry: Bool = false) {
        let wanted = chat.pet.preferences.projectSendChannel == .core
        guard enabled != wanted || retry else {return}
        enabled = wanted
        if wanted && hub == nil {
            PetCoreMonitor.shared.status = "正在连接…"
            do {hub = try launch(["hub"])}
            catch {PetCoreMonitor.shared.status = error.localizedDescription}
        } else if !wanted {disconnectUnusedHub()}
    }
    private func disconnectUnusedHub() {
        guard !enabled, let pipe = hub,
              !submissions.values.contains(where:{$0.pipe === pipe}),
              !cards.values.contains(where:{$0.pipe === pipe}) else {return}
        hub = nil
        close(pipe,reason:"已切换通信方式")
    }
    func hasSubmission(_ c: Conversation) -> Bool {
        c.threadID.flatMap {submissions[$0]} != nil
    }
    private func launch(_ args: [String]) throws -> CorePipe {
        let pipe = CorePipe(Self.binary,args)
        var env = ProcessInfo.processInfo.environment
        env["CODEX_PET_CLI"] = try CodexConnection.executable().path
        pipe.process.environment = env
        try pipe.run(receive:{ [weak self] in self?.receive($0,from:pipe) },
                     ended:{ [weak self] reason in self?.close(pipe,reason:reason) })
        pipes[pipe.id] = pipe
        return pipe
    }
    private func close(_ pipe: CorePipe, reason: String) {
        guard pipes.removeValue(forKey:pipe.id) != nil else {return}
        pipe.close()
        let reason = errors.removeValue(forKey:pipe.id) ?? reason
        if hub === pipe {hub = nil; PetCoreMonitor.shared.status = reason}
        if let (c,_,_) = reopening.removeValue(forKey:pipe.id) {notes[c.key] = reason}
        if opening.remove(pipe.id) != nil && !chat.closing {showError("无法新建独立会话",PetFailure(message:reason))}
        for (_,r) in routes.filter({$0.value.pipe === pipe}) {forgetRoute(r,reason:reason)}
        for card in cards.values.filter({$0.pipe === pipe}) {remove(card,reason:reason)}
        if !chat.closing {chat.refresh()}
    }
    func clear() {
        shutdown(); notes.removeAll(); enabled = false; configure()
    }
    func shutdown() {for pipe in Array(pipes.values) {close(pipe,reason:"连接已关闭")}}
    private func forgetRoute(_ r: Route, reason: String) {
        routes.removeValue(forKey:r.thread)
        if let p = submissions.removeValue(forKey:r.thread) {notes[p.key] = reason}
        if let c = conversation(r.thread), !r.sidecar, c.turns.isEmpty,
           chat.selected !== c, chat.composerSelection !== c {
            chat.store.conversations.removeAll {$0 === c}
            notes.removeValue(forKey:c.key)
        }
        if r.sidecar, let c = conversation(r.thread) {
            notes[c.key] = reason
            if let turn = c.turns.last(where:{$0.id == r.turn}), !turn.finished {
                chat.pet.stopObservingTask(turn.key)
            }
        }
    }
    private func conversation(_ thread: String) -> Conversation? {
        chat.store.conversations.first {$0.threadID == thread}
    }
    func isActive(_ c: Conversation, turn: Turn) -> Bool {
        guard let thread = c.threadID, let route = routes[thread] else {return false}
        return route.active && route.turn == turn.id
    }
    func isBusy(_ c: Conversation) -> Bool {
        guard let thread = c.threadID else {return false}
        return submissions[thread] != nil || cards.values.contains {$0.thread == thread} || reopening.values.contains {$0.0 === c} ||
            (routes[thread].map {$0.sidecar && $0.active} ?? false)
    }
    var hasPendingWork: Bool {
        !submissions.isEmpty || !reopening.isEmpty || !opening.isEmpty || !cards.isEmpty || routes.values.contains {$0.sidecar && $0.active}
    }
    func forget(_ c: Conversation) {
        defer {notes.removeValue(forKey:c.key)}
        guard let thread = c.threadID, let r = routes[thread] else {return}
        if r.sidecar {close(r.pipe,reason:"会话已关闭")} else {forgetRoute(r,reason:"会话已关闭")}
    }
    private func releaseIdleSidecars(except current: CorePipe) {
        for r in routes.values.filter({$0.sidecar && !$0.active && $0.pipe !== current && submissions[$0.thread] == nil}) {
            close(r.pipe,reason:"发送后继续这条独立会话")
        }
    }
    func newSession() {
        guard !chat.store.isReadOnly else {chat.pet.showSettings(section:.advanced); return}
        let panel = NSOpenPanel()
        panel.title = "选择独立会话的工作目录"; panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let dir = panel.url else {return}
        do {let pipe = try launch(["sidecar",dir.path]); opening.insert(pipe.id)}
        catch {showError("无法新建独立会话",error)}
    }
    private func waitingForCurrentHook(_ route: Route) -> Bool {
        guard !route.sidecar, let active = chat.desktopSession.observedTurns.first(where:{$0.threadID == route.thread && $0.active}) else {return false}
        // A just-opened Desktop window can report its current turn before the first project Hook.
        return !route.active || active.turnID != route.turn
    }
    // Only visible desktop threads request the owner snapshot. A new pipe, turn or model gets a new scope.
    func refreshModelDetails(_ conversation: Conversation, userInitiated: Bool) {
        guard let thread = conversation.threadID, let route = routes[thread], route.writable, !route.sidecar,
              !waitingForCurrentHook(route), route.model?.effort == nil || route.model?.tier == nil else { return }
        let details = route.details
        guard !details.fetching else { return }
        if let requested = details.requestedAt, !userInitiated || Date().timeIntervalSince(requested) < 5 { return }
        details.fetching = true
        details.requestedAt = Date()
        DesktopReply.prepareConnection(thread: thread, timeout: 4) { [weak self] result in
            guard let self, self.routes[thread]?.details === details else { return }
            details.fetching = false
            if case let .success(connection) = result { details.owner = connection.settings }
            else { details.owner = nil }
            self.chat.refresh()
        }
    }
    func apply(to state: inout ChatInputState, conversation c: Conversation) -> Bool {
        guard let thread = c.threadID else {return false}
        guard let r = routes[thread] else {
            guard c.coreSidecar == true else {return false}
            state.sending = reopening.values.contains {$0.0 === c}
            state.desktopReady = true; state.modelNote = .viewInCodex; state.replyMode = .start
            state.replyNote = state.sending ? "正在恢复独立会话…" : notes[c.key] ?? "发送后继续这条独立会话"
            return true
        }
        let waitingForHook = waitingForCurrentHook(r)
        if !waitingForHook, var model = r.model {
            if !r.sidecar, r.writable, let owner = r.details.owner, owner.model == model.name {
                model.effort = model.effort ?? owner.effort
                model.tier = model.tier ?? owner.serviceTier
            }
            state.hookModel = model
        } else if !waitingForHook && !r.sidecar && r.writable {
            state.modelSettings = r.details.owner
        }
        let coreSending = submissions[thread] != nil
        if waitingForHook && r.writable && !coreSending {return false}
        state.executing = waitingForHook || r.active; state.ownsRunningTask = r.sidecar && r.active
        state.desktopReady = true; state.modelNote = .viewInCodex
        state.sending = coreSending || state.sending
        state.replyMode = r.writable && !waitingForHook ? (r.active ? .steer : .start) : nil
        if !r.sidecar && !coreSending, state.sending || state.unconfirmed || notes[c.key] == nil,
           let note = chat.desktopSession.replyNote(c.key,turnID:r.turn) {
            state.replyNote = note
            return true
        }
        state.replyNote = notes[c.key] ?? (r.sidecar ? (r.active ? "插话会送进当前轮次" : "发送给独立会话")
            : !r.writable ? "此会话使用另一份 Codex 数据目录" : r.active ? "补话会在工具结束或本轮收尾时交给 Codex" : "发送到原会话队列")
        return true
    }
    func submit(_ text: String, to c: Conversation, entry: ChatEntry) -> Bool {
        guard let thread = c.threadID else {return false}
        guard let r = routes[thread] else {
            guard c.coreSidecar == true else {return false}
            guard !isBusy(c) else {return true}
            do {
                let pipe = try launch(["sidecar",c.cwd,thread])
                reopening[pipe.id] = (c,text,entry); notes[c.key] = nil
            } catch {notes[c.key] = error.localizedDescription}
            chat.refresh(); return true
        }
        guard !waitingForCurrentHook(r), r.writable, submissions[thread] == nil, !chat.desktopSession.sending(c.key), !chat.desktopSession.unconfirmed(c.key) else {return true}
        let id = UUID().uuidString, supplement = r.active && !r.sidecar
        submissions[thread] = Submission(pipe:r.pipe,request:id,key:c.key,text:text,entry:entry,turn:r.turn,supplement:supplement)
        do {
            try r.pipe.send(["action":supplement ? "supplement" : "reply","thread":thread,
                             "turn":r.turn as Any? ?? NSNull(),"clientRequest":id,"text":text,"expectIdle":!r.sidecar && !r.active])
            notes[c.key] = supplement ? "等待本轮 Hook…" : "正在提交…"
        } catch {submissions[thread] = nil; notes[c.key] = error.localizedDescription}
        chat.refresh(); return true
    }
    func stop(_ c: Conversation) {
        guard let thread = c.threadID, let r = routes[thread], r.sidecar, r.active, let turn = r.turn else {return}
        do {try r.pipe.send(["action":"stop","thread":thread,"turn":turn])}
        catch {notes[c.key] = error.localizedDescription; chat.refresh()}
    }

    private func receive(_ f: PetCoreFrame, from pipe: CorePipe) {
        guard !chat.closing, pipes[pipe.id] != nil, let event = f["event"] as? String else {return}
        defer {disconnectUnusedHub()}
        if event == "ready", hub === pipe {PetCoreMonitor.shared.status = "正在监听项目 Hook"; return}
        let reason = f["message"] as? String ?? "原请求已结束"
        let request = f["clientRequest"] as? String
        if let id = request, let (card,done) = answers[id], card.pipe === pipe, f["thread"] as? String == card.thread,
           event == "error" || (event == "answered" && f["card"] as? String == card.id) {
            answers[id] = nil; done(event == "error" ? PetFailure(message:reason) : nil); return
        }
        if event == "remove", let id = f["card"] as? String, let card = cards[pipe.id.uuidString + ":" + id] {
            remove(card,reason:reason); return
        }
        guard let thread = f["thread"] as? String, !thread.isEmpty else {
            if event == "error" {errors[pipe.id] = reason; if pipe === hub {PetCoreMonitor.shared.status = reason}}
            return
        }
        if event == "card" {present(f,thread:thread,pipe:pipe); return}
        if event == "session" {session(f,thread:thread,pipe:pipe); return}
        guard let r = routes[thread], r.pipe === pipe, let c = conversation(thread) else {return}
        switch event {
        case "closed": forgetRoute(r,reason:"会话已关闭")
        case "sessionModel":
            guard !r.sidecar, let turn = f["turn"] as? String, turn == r.turn,
                  let model = PetCoreModel(f) else {return}
            if r.model?.name != model.name { routes[thread]?.details = ModelDetails() }
            routes[thread]?.model = model
        case "fileChange":
            guard r.sidecar, r.active, let id = f["turn"] as? String, id == r.turn,
                  let turn = c.turns.last(where: { $0.id == id }), !turn.finished,
                  let item = f["item"] as? String, let changes = f["changes"] as? [[String:Any]] else { return }
            r.changes.record(id: item, item: ["type":"fileChange", "status":"completed", "changes":changes])
            turn.fileEdits = r.changes.merged
            chat.scheduleSave()
        case "message":
            guard r.sidecar, let turn = c.turns.last(where:{$0.id == f["turn"] as? String}),
                  let text = f["text"] as? String else {return}
            turn.messages += (turn.messages.isEmpty ? "" : "\n\n") + text
            turn.lastMessageAt = Date()
            if f["phase"] as? String == "final_answer" {turn.final = text}
            else {chat.pet.say("Codex",body:text,kind:"task",thread:c.key,purpose:.progress,personalizeTitle:false,
                         timing:.init(start:turn.date,key:turn.key),messageID:f["item"] as? String,fileEdits:turn.fileEdits ?? [])}
            chat.scheduleSave()
        case "error" where request == nil, "notice": notes[c.key] = reason
        default:
            guard let p = submissions[thread], p.pipe === pipe, p.request == request, p.key == c.key else {return}
            switch event {
            case "hookWaiting": notes[c.key] = "等待工具结束或本轮收尾"
            case "error": submissions[thread] = nil; notes[c.key] = reason
            case "hookWritten", "queued", "submitted":
                guard !p.supplement || (event == "hookWritten" && f["turn"] as? String == p.turn) else {return}
                submissions[thread] = nil
                notes[c.key] = event == "queued" ? "已加入原会话队列" : event == "submitted" ? "已提交给 Codex" :
                    (f["hook"] as? String == "Stop" ? "已在本轮收尾时交回补话" : "已在工具结束时交回补话")
                if r.sidecar, let id = f["turn"] as? String, let turn = c.turns.last(where:{$0.id == id}) {
                    turn.input += (turn.input.isEmpty ? "" : "\n\n") + p.text
                    if c.turns.count == 1 && c.localTitle == nil {c.title = String(turn.input.prefix(36))}
                    chat.scheduleSave()
                }
                chat.desktopSession.onSubmitted(c.key,p.text,p.entry)
                if event == "queued", !r.sidecar, let threadID = UUID(uuidString:thread),
                   let receipt = (f["receipt"] as? String).flatMap(UUID.init(uuidString:)) {
                    DesktopQueue.wake(threadID,receipt:receipt)
                }
            default: return
            }
        }
        chat.refresh()
    }

    private func session(_ f: PetCoreFrame, thread: String, pipe: CorePipe) {
        guard !chat.store.isReadOnly, !chat.store.deletedThreads.contains(thread) else {return}
        let sidecar = f["source"] as? String == "sidecar"
        guard sidecar || (hub === pipe && (enabled || submissions[thread] != nil)) else {return}
        if let old = routes[thread], old.pipe !== pipe {return}
        if let saved = conversation(thread), !saved.external || (saved.coreSidecar == true && !sidecar) {return}
        let resuming = reopening[pipe.id]
        if let resuming, resuming.0.threadID != thread {close(pipe,reason:"恢复的会话与所选会话不一致"); return}
        let cwd = f["cwd"] as? String ?? "", existing = conversation(thread)
        let c = existing ?? chat.store.create(cwd:cwd,external:true)
        if existing == nil {
            c.threadID = thread; c.coreSidecar = sidecar ? true : nil
            c.title = (sidecar ? "独立会话 · " : "Codex · ") + URL(fileURLWithPath:cwd).lastPathComponent
        }
        let active = f["active"] as? Bool == true, turnID = f["turn"] as? String, phase = f["phase"] as? String
        let previous = routes[thread]
        let sameTurn = previous.flatMap { $0.pipe === pipe && $0.turn == turnID ? $0 : nil }
        let reported = PetCoreModel(f)
        let r = Route(pipe:pipe,thread:thread,turn:turnID,active:active,sidecar:sidecar,
                      writable:f["reply"] as? Bool == true,model:reported,
                      changes:sameTurn?.changes ?? TurnFileChanges(),
                      details:sameTurn.flatMap { $0.model?.name == reported?.name ? $0.details : nil } ?? ModelDetails())
        routes[thread] = r
        if previous?.turn != turnID || previous?.active != active {notes[c.key] = nil}
        if sidecar, let turnID, phase != "ready" {
            let existingTurn = c.turns.last {$0.id == turnID}
            let turn = existingTurn ?? Turn()
            if existingTurn == nil {turn.id = turnID; turn.owned = true; c.turns.append(turn)}
            if active && !turn.finished {
                turn.status = "inProgress"
                if previous?.active != true || previous?.turn != turnID {chat.pet.taskStarted(turn.key)}
            } else if let phase, TaskOutcome.terminalStatuses.contains(phase), !turn.finished {
                turn.status = phase; turn.finished = true; turn.completedAt = Date()
                chat.pet.taskEnded(turn.key,status:phase)
                let error = f["message"] as? String ?? ""
                turn.error = error
                chat.pet.say(chat.pet.preferences.taskResultLine(phase),body:TaskOutcome.body(status:phase,error:error,final:turn.final),
                             kind:"task",thread:c.key,purpose:phase == "completed" ? .result : .attention,personalizeTitle:false,
                             timing:.init(start:turn.date,key:turn.key,finished:turn.completedAt,status:phase),
                             messageID:"result",fileEdits:turn.fileEdits ?? [],completionFooter:TurnCompletion(turn,completedAt:turn.completedAt))
            }
        }
        if !sidecar, let turnID {
            externalMessage(f, phase:phase, id:turnID, in:c)
            if let turn = c.turns.last(where:{$0.id == turnID}), !turn.finished {
                if phase == "Stop" {turn.status = "hookStopped"}
                else if phase == "Interrupt" {turn.status = "interrupted"}
            }
        }
        if sidecar || existing == nil || f["text"] is String || phase == "Interrupt" || phase == "Stop" {chat.scheduleSave()}
        chat.refresh()
        if sidecar && !active {releaseIdleSidecars(except:pipe)}
        if opening.remove(pipe.id) != nil {chat.pet.onReply(c.key)}
        if let (original,text,entry) = reopening.removeValue(forKey:pipe.id), original === c {
            _ = submit(text,to:c,entry:entry)
        }
    }
    private func externalMessage(_ frame: PetCoreFrame, phase: String?, id: String, in c: Conversation) {
        guard phase == "UserPromptSubmit" || phase == "Stop", let raw = frame["text"] as? String,
              !raw.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {return}
        if phase == "UserPromptSubmit" && raw.trimmingCharacters(in:.whitespacesAndNewlines).hasPrefix("<send_user_message_question_reply>") {return}
        let existing = c.turns.last {$0.id == id}
        let turn = existing ?? Turn()
        if existing == nil {
            turn.id = id; turn.owned = false; turn.status = "inProgress"; c.turns.append(turn)
        }
        let timing = TaskTiming(start:turn.date,key:(c.threadID ?? c.key)+":"+id)
        if phase == "UserPromptSubmit" {
            let text = UserInputText.display(raw)
            guard !turn.hookPromptShown, turn.input.isEmpty, !turn.finished else {return}
            turn.input = text; turn.hookPromptShown = true
            if c.turns.count == 1 && c.localTitle == nil {c.title = String(text.prefix(36))}
            chat.showUserMessage(text,in:c,timing:timing,messageID:"task-received")
        } else if !turn.finished && (!turn.hookReplyShown || turn.final != raw) {
            turn.final = raw; turn.hookReplyShown = true; turn.lastMessageAt = Date()
            chat.pet.say("Codex 回复",body:raw,kind:"task",thread:c.key,purpose:.result,personalizeTitle:false,
                         timing:timing,messageID:"hook-reply")
        }
    }
    func hasCard(thread: String, turn: String) -> Bool {
        cards.values.contains {$0.thread == thread && $0.turn as? String == turn}
    }
    private func remove(_ card: Card, reason: String) {
        cards.removeValue(forKey:card.key)
        for (id,(_,done)) in answers.filter({$0.value.0.key == card.key}) {
            answers.removeValue(forKey:id); done(PetFailure(message:reason))
        }
        chat.pet.bubble.resolveQuestions(taskKey:card.key)
    }
    private func answer(_ card: Card, decision: String, values: [String:String] = [:], done: @escaping (Error?) -> Void) {
        guard cards[card.key] != nil, !answers.values.contains(where:{$0.0.key == card.key}) else {
            done(PetFailure(message:"原请求已结束或正在提交")); return
        }
        let id = UUID().uuidString
        answers[id] = (card,done)
        do {try card.pipe.send(["action":"answer","thread":card.thread,"turn":card.turn,"card":card.id,
                                "decision":decision,"answers":values,"clientRequest":id])}
        catch {answers[id] = nil; done(error)}
    }
    private func present(_ f: PetCoreFrame, thread: String, pipe: CorePipe) {
        guard let id = f["card"] as? String, let kind = f["kind"] as? String else {return}
        let card = Card(pipe:pipe,thread:thread,turn:f["turn"] ?? NSNull(),id:id)
        guard cards[card.key] == nil else {return}
        cards[card.key] = card
        let choices = f["allowed"] as? [String] ?? ["allow","deny","host"]
        let isQuestion = kind == "question"
        if (pipe === hub && !enabled) || chat.pet.hidden || !chat.pet.preferences.allows(.attention) || chat.store.deletedThreads.contains(thread) {
            let decision = isQuestion ? "cancel" : choices.contains("host") ? "host" : choices.contains("deny") ? "deny" : "cancel"
            answer(card,decision:decision) {_ in}; return
        }
        let key = conversation(thread)?.key, timing = TaskTiming(key:card.key)
        if isQuestion {
            let questions = (f["questions"] as? [PetCoreFrame] ?? []).compactMap { q -> TaskQuestion? in
                guard let prompt = q["question"] as? String, let id = q["id"] as? String else {return nil}
                let options = (q["options"] as? [PetCoreFrame] ?? []).compactMap { o -> TaskQuestionOption? in
                    guard let title = o["label"] as? String else {return nil}
                    return TaskQuestionOption(title:title,detail:o["description"] as? String,recommended:false)
                }
                return TaskQuestion(prompt:prompt,options:options,id:id,allowsOther:q["isOther"] as? Bool == true,skipsWholeForm:true)
            }
            let form = QuestionPresentation(questions:questions,submit:{ [weak self] values,done in
                self?.answer(card,decision:"answer",values:values,done:done)
            },skip:{ [weak self] skipped in
                if skipped.count == questions.count {self?.answer(card,decision:"cancel") {_ in}}
            })
            chat.pet.say("Codex 有问题要问",body:questions.map(\.prompt).joined(separator:"\n"),kind:"task",thread:key,
                         purpose:.attention,personalizeTitle:false,attentionAction:true,timing:timing,question:form,messageID:id)
        } else {
            let approval = DesktopApproval(core:f,thread:thread,turn:f["turn"] as? String ?? "",card:id,choices:choices) { [weak self] decision,done in
                self?.answer(card,decision:decision,done:done)
            }
            chat.pet.say("Codex 请求审批",body:approval.details,kind:"task",thread:key,purpose:.attention,
                         personalizeTitle:false,attentionAction:true,timing:timing,messageID:id,approval:ApprovalPresentation(approval))
        }
    }
}
