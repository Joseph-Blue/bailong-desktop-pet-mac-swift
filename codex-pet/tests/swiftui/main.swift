import AppKit

// Uses the production composer and history editor with a private hub and isolated history.
_ = NSApplication.shared
let testRoot = URL(fileURLWithPath:ProcessInfo.processInfo.environment["CODEX_PET_RUNTIME"]!)
let defaults = UserDefaults(suiteName:"pet-core-test-" + UUID().uuidString)!
defaults.set("core",forKey:ProjectSendChannel.key)
defaults.set(false,forKey:"showWorkspaceStatus")
let pet = PetController(catalog:try Catalog.load(),defaults:defaults)
let chat = try ChatController(pet:pet)
defer {chat.shutdown({})}
func waitFor(_ message:String, _ condition:() -> Bool) {
    let end = Date().addingTimeInterval(5)
    while !condition(), Date() < end {RunLoop.main.run(until:Date().addingTimeInterval(0.01))}
    precondition(condition(), message)
}
func controls(in window:NSWindow) -> [NSAccessibilityProtocol] {
    window.contentView?.layoutSubtreeIfNeeded()
    func descendants(_ element:NSAccessibilityProtocol) -> [NSAccessibilityProtocol] {
        let children = (element.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityProtocol }
        return [element] + children.flatMap(descendants)
    }
    return descendants(window)
}
@discardableResult func hook(_ event:String,_ thread:String,_ turn:String,_ props:[String:Any] = [:]) throws -> String {
    let p = Process(), input = Pipe(), output = Pipe()
    p.executableURL = PetCoreSessions.binary; p.arguments = ["hook"]
    p.standardInput = input; p.standardOutput = output
    try p.run()
    let payload:[String:Any] = ["hook_event_name":event,"session_id":thread,"turn_id":turn,"cwd":testRoot.path]
    try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:payload.merging(props){_,new in new}))
    try input.fileHandleForWriting.close()
    waitFor("Hook 未结束"){!p.isRunning}
    precondition(p.terminationStatus == 0)
    return String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
}
waitFor("核心未监听"){PetCoreMonitor.shared.status == "正在监听项目 Hook"}
let a = UUID().uuidString, b = UUID().uuidString, turn = UUID().uuidString, model = "gpt-6.2-sol"
try hook("UserPromptSubmit",a,turn,["prompt":"测试对话 A","model":model])
try hook("UserPromptSubmit",b,UUID().uuidString,["prompt":"测试对话 B"])
waitFor("两个原对话应同时出现"){chat.store.conversations.filter{$0.threadID == a || $0.threadID == b}.count == 2}
let first = chat.store.conversations.first{$0.threadID == a}!, second = chat.store.conversations.first{$0.threadID == b}!
chat.selectConversation(first.key,entry:.composer)
chat.selectConversation(first.key,entry:.history)
let windows: [(ChatEntry,NSWindow,MessageEditor)] = [(.composer,chat.ui.composer,chat.ui.composerEditor),
                                                    (.history,chat.ui.history,chat.ui.historyEditor)]
waitFor("项目模型应在两个输入栏显示") {
    chat.ui.prepareComposer()
    return windows.allSatisfy { _,window,_ in
        controls(in:window).contains {($0.accessibilityValue() as? String) == ModelPresentation.name(model)}
    }
}
chat.ui.composerEditor.string = "从桌宠补一句"
chat.ui.submit(chat.ui.composerEditor)
precondition(chat.petCore.isBusy(first))
chat.selectConversation(second.key,entry:.composer)
chat.ui.composerEditor.string = "另一条对话的草稿"
let output = try hook("PostToolUse",a,turn)
precondition(output.contains("从桌宠补一句"))
waitFor("补话回执"){!chat.petCore.isBusy(first)}
precondition(chat.ui.composerEditor.string == "另一条对话的草稿")
chat.selectConversation(first.key,entry:.composer)
precondition(chat.ui.composerEditor.string.isEmpty)
try hook("Stop",a,turn,["last_assistant_message":"同一轮的答复"])
waitFor("Hook 文本应回到原会话"){first.turns.last?.final == "同一轮的答复"}
chat.selectConversation(first.key,entry:.history)
chat.ui.historyEditor.string = "通过历史窗口排队"
chat.ui.submit(chat.ui.historyEditor)
waitFor("队列回执应清除历史窗口原稿"){chat.ui.historyEditor.string.isEmpty}
let delivered = try String(contentsOf:testRoot.appendingPathComponent("queue-delivery"),encoding:.utf8)
precondition(delivered.contains(a) && delivered.contains("通过历史窗口排队"))

let nextTurnAfter = UUID().uuidString
chat.desktopSession.observedTurns = [ObservedDesktopTurn(key:second.key,threadID:b,turnID:nextTurnAfter,
    status:"waitingForApproval",start:Date(),end:nil,title:second.title,activity:nil,connectionFailed:false,directory:testRoot.path,fileEdits:[])]
chat.selectConversation(second.key,entry:.composer)
chat.selectConversation(second.key,entry:.history)
let submit = chat.ui.onSubmit
var queuedEntries = [ChatEntry]()
chat.ui.onSubmit = { key,text,entry,after in
    precondition(key == second.key && text == "验证排到下一轮" && after == nextTurnAfter)
    queuedEntries.append(entry)
}
for (_,window,editor) in windows {
    editor.string = "验证排到下一轮"
    var action: NSAccessibilityProtocol?
    waitFor("应提供已启用的排到下一轮按钮") {
        chat.ui.prepareComposer()
        action = controls(in:window).first {
            $0.accessibilityRole() == .button && $0.accessibilityLabel() == ChatInputState.sendTitle(nextTurnAfter:nextTurnAfter) && $0.isAccessibilityEnabled()
        }
        return action != nil
    }
    precondition(action?.accessibilityPerformPress() == true)
}
precondition(queuedEntries == [.composer,.history])
chat.ui.onSubmit = submit
chat.desktopSession.observedTurns = []

let mcp = CorePipe(PetCoreSessions.binary,["mcp"])
var mcpAnswer: String?
try mcp.run(receive:{ frame in
    guard let result = frame["result"] as? PetCoreFrame else {return}
    mcpAnswer = (result["content"] as? [PetCoreFrame])?.first?["text"] as? String
},ended:{_ in})
try mcp.send(["jsonrpc":"2.0","id":1,"method":"tools/call","params":["name":"ask_user","arguments":["question":"选哪一个？","options":["甲","乙"]],
              "_meta":["x-codex-turn-metadata":["thread_id":a,"turn_id":turn]]]])
waitFor("问卷应进入实际气泡"){pet.bubble.onQuestionSubmit != nil && pet.bubble.relatedConversation == first.key}
var acknowledged = false
pet.bubble.onQuestionSubmit?(["answer":"乙"]) { error in
    precondition(error == nil); acknowledged = true
}
waitFor("答案须回到原 MCP 请求"){acknowledged && mcpAnswer == "乙"}
mcp.close()
// Only the saved sidecar is eligible for thread/resume.
let saved = chat.store.create(cwd:testRoot.path,external:true)
saved.threadID = "owned-thread"; saved.coreSidecar = true
chat.selectConversation(saved.key,entry:.history)
chat.ui.historyEditor.string = "start"
chat.ui.submit(chat.ui.historyEditor)
waitFor("恢复原独立会话并开轮"){saved.turns.last?.input == "start"}
chat.ui.historyEditor.string = "steer"
chat.ui.submit(chat.ui.historyEditor)
waitFor("同轮插话有回执"){saved.turns.last?.input.hasSuffix("steer") == true}
chat.ui.onStop(saved.key)
waitFor("停止原轮"){saved.turns.last?.status == "interrupted"}
chat.store.finish()
let disk = try HistoryStore(directory:Paths.data)
precondition(disk.conversations.first {$0.threadID == saved.threadID}?.coreSidecar == true)
print("通过：临时输入和历史的模型栏与忙时排队入口、同轮补话、跨会话草稿、气泡答复、历史入队、气泡问卷回执、独立会话恢复、插话、停止与重启身份")
