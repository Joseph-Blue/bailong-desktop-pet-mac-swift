import SwiftUI

// AppKit supplies GIF playback and the selectable transcript in this standalone core client.
private struct SystemView<Content: NSView>: NSViewRepresentable {
    let view: Content
    func makeNSView(context: Context) -> Content { view }
    func updateNSView(_ view: Content, context: Context) {}
}

private struct SessionPanel: View {
    @ObservedObject var pet: Pet
    private func answer(_ session: Session, _ id: String, _ key: String) -> Binding<String> {
        Binding(get: { pet.cardDrafts[id]?[key] ?? "" }, set: { value in
            guard pet.selected === session, pet.visibleCard == id else { return }
            pet.cardDrafts[id, default: [:]][key] = value
        })
    }
    @ViewBuilder private func form(_ card:PetCoreFrame, _ session:Session, _ id:String) -> some View {
        let question = card["kind"] as? String == "question"
        if question {
            let questions = card["questions"] as? [PetCoreFrame] ?? []
            ForEach(questions.indices,id:\.self) { index in
                let item = questions[index]
                if let key = item["id"] as? String {
                    let title = item["question"] as? String ?? ""
                    let binding = answer(session,id,key)
                    let options = item["options"] as? [PetCoreFrame] ?? []
                    Text(title)
                    HStack {
                        if options.isEmpty || item["isOther"] as? Bool == true {
                            TextField(title,text:binding).labelsHidden()
                        }
                        if !options.isEmpty {
                            Menu {
                                ForEach(options.indices,id:\.self) { i in
                                    if let label = options[i]["label"] as? String {
                                        Button(label) { binding.wrappedValue = label }.help(options[i]["description"] as? String ?? label)
                                    }
                                }
                            } label: {
                                Text(binding.wrappedValue.isEmpty || item["isOther"] as? Bool == true ? "选择答案" : binding.wrappedValue)
                            }.accessibilityLabel(title)
                        }
                    }
                }
            }
        }
        let allowed = card["allowed"] as? [String] ?? ["allow","deny","host"]
        let choices = question ? [("answer","提交答案"),("cancel","跳过")] :
            [("allow","允许这一次"),("deny","拒绝"),("host","交回 Codex"),("cancel","中断")].filter { allowed.contains($0.0) }
        HStack {
            ForEach(choices,id:\.0) { decision,title in
                Button(title) { pet.respond(decision,session:session,card:card,id:id) }
            }
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                SystemView(view:pet.image).frame(width:54,height:54).accessibilityLabel("桌宠动画")
                Picker("会话",selection:Binding(get:{ pet.selected.map(ObjectIdentifier.init) }, set:{ id in
                    guard let next = pet.sessions.first(where:{ ObjectIdentifier($0) == id }) else { return }
                    pet.selected = next; pet.refresh()
                })) {
                    if pet.sessions.isEmpty { Text("等待会话").tag(ObjectIdentifier?.none) }
                    ForEach(pet.sessions,id:\.selfID) { session in
                        Text((session.cards.isEmpty ? "" : "● ") + session.title).tag(Optional(session.selfID))
                    }
                }.labelsHidden()
                Button("新建会话…",action:pet.newSession)
            }
            ProjectHooksView(hooks:pet.projectHooks)
            SystemView(view:pet.scroll).frame(maxWidth:.infinity,maxHeight:.infinity)
            if let session = pet.selected, let card = session.cards.first, let id = pet.visibleCard {
                ScrollView {
                    VStack(alignment:.leading,spacing:6) { form(card,session,id) }.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(height:145).id(id)
            }
            if !pet.caption.isEmpty { Text(pet.caption).font(.callout).foregroundStyle(.secondary) }
            HStack {
                let session = pet.selected
                TextField("回复所选会话",text:Binding(get:{session?.draft ?? ""},set:{ text in
                    if let session, pet.selected === session { pet.editDraft(text,in:session) }
                })).disabled(!pet.canReply && (session?.draft.isEmpty ?? true)).onSubmit(pet.reply)
                Button(session?.supplementing == true ? "补一句" : "发送",action:pet.reply).disabled(!pet.canSend)
                if session?.state["source"] as? String == "sidecar" {
                    Button("停止",action:pet.stop).disabled(session?.state["active"] as? Bool != true)
                }
            }
        }.padding(12)
    }
}

final class Bubble: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class Session {
    var selfID: ObjectIdentifier { ObjectIdentifier(self) }
    let channel: CorePipe
    let thread: String
    var state = PetCoreFrame()
    var text = "", draft = "", notice = ""
    var sending: (id: String, text: String, turn: String?)?
    var supplementing: Bool { state["source"] as? String == "external" && state["active"] as? Bool == true }
    var cards: [PetCoreFrame] = []
    init(_ channel: CorePipe, _ thread: String) { self.channel = channel; self.thread = thread }
    var title: String {
        let cwd = state["cwd"] as? String ?? ""
        let folder = URL(fileURLWithPath: cwd).lastPathComponent
        let source = state["source"] as? String == "sidecar" ? "独立" : (cwd.isEmpty ? "问卷" : "外部")
        return [source, cwd.isEmpty ? nil : folder, String(thread.suffix(8))].compactMap { $0 }.joined(separator: " · ")
    }
}

final class Pet: NSObject, NSApplicationDelegate, ObservableObject, NSMenuItemValidation {
    let binary: URL
    let panel = Bubble(contentRect: NSRect(x: 0, y: 0, width: 460, height: 430),
                       styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    let image = NSImageView(), bodyText = NSTextView(), scroll = NSScrollView()
    lazy var projectHooks = ProjectHooks(binary: binary)
    var caption = ""
    var canReply: Bool { selected?.state["reply"] as? Bool == true }
    var canSend: Bool {
        guard let selected else { return false }
        return canReply && selected.sending == nil && !selected.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    var channels: [UUID: CorePipe] = [:], sessions: [Session] = []
    var selected: Session?, visibleCard: String?, skinURL: URL?
    @Published var cardDrafts: [String: [String: String]] = [:]
    var skinState = "", globalNotice = ""
    var lastSkin: URL?
    var statusItem: NSStatusItem!
    init(binary: URL) { self.binary = binary }

    func applicationDidFinishLaunching(_ notification: Notification) {
        _ = signal(SIGPIPE, SIG_IGN)
        panel.title = "Codex 桌宠"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 400, height: 320)
        panel.setFrameAutosaveName("CodexPetBubble")
        image.imageScaling = .scaleProportionallyUpOrDown
        image.setAccessibilityLabel("桌宠动画")
        bodyText.isEditable = false; bodyText.isSelectable = true
        bodyText.drawsBackground = false; bodyText.font = .systemFont(ofSize: NSFont.systemFontSize)
        bodyText.isVerticallyResizable = true; bodyText.textContainer?.widthTracksTextView = true
        bodyText.autoresizingMask = [.width]
        scroll.documentView = bodyText; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        panel.contentViewController = NSHostingController(rootView:SessionPanel(pet:self))
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "bubble.left", accessibilityDescription: "Codex 桌宠")
        let menu = NSMenu()
        for (title, selector) in [("显示气泡", #selector(show)), ("选择动画目录…", #selector(chooseSkin)), ("退出", #selector(quit))] {
            let item = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
            item.target = self
        }
        let close = NSMenuItem(title: "关闭所选独立会话", action: #selector(closeSidecar), keyEquivalent: "")
        close.target = self
        menu.insertItem(close, at: 1)
        let hooks = NSMenuItem(title: "项目 Hook", action: nil, keyEquivalent: "")
        hooks.submenu = projectHooks.hookMenu()
        menu.insertItem(hooks, at: 2)
        statusItem.menu = menu
        skinURL = UserDefaults.standard.url(forKey: "CodexPetSkinDirectory")
        launch(["hub"])
        projectHooks.restore()
        refresh()
        panel.center()
        panel.orderFrontRegardless()
        updateImage("idle")
        NotificationCenter.default.addObserver(self, selector: #selector(hidden), name: NSWindow.willCloseNotification, object: panel)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(motion), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    func launch(_ args: [String]) {
        let channel = CorePipe(binary, args)
        do {
            try channel.run(receive: { [weak self] in self?.receive($0, from: channel) },
                            ended: { [weak self] message in
                guard let self else { return }
                self.channels.removeValue(forKey: channel.id)
                for s in self.sessions.filter({ $0.channel === channel }) { self.forget(s) }
                self.globalNotice = message; self.refresh()
            })
            channels[channel.id] = channel
        } catch { globalNotice = error.localizedDescription; refresh() }
    }

    func forget(_ s: Session) {
        for card in s.cards { if let id = card["card"] as? String {cardDrafts.removeValue(forKey: id)} }
        sessions.removeAll { $0 === s }
        if selected === s { selected = sessions.first }
    }
    func receive(_ v: PetCoreFrame, from channel: CorePipe) {
        let event = v["event"] as? String ?? ""
        if event == "ready" { return }
        if event == "remove", let id = v["card"] as? String {
            for s in sessions.filter({ $0.channel === channel }) {
                s.cards.removeAll { $0["card"] as? String == id }
                if s.cards.isEmpty && s.state.isEmpty { forget(s) }
            }
            cardDrafts.removeValue(forKey: id); refresh(); return
        }
        guard let thread = v["thread"] as? String, !thread.isEmpty else {
            if let m = v["message"] as? String { globalNotice = m; refresh() }
            return
        }
        let existing = sessions.first { $0.channel === channel && $0.thread == thread }
        guard existing != nil || event == "session" || event == "card" else { return }
        let s = existing ?? Session(channel, thread)
        if existing == nil { sessions.append(s); if selected == nil { selected = s } }
        switch event {
        case "session":
            if existing == nil, v["source"] as? String == "sidecar" { selected = s }
            if s.state["turn"] as? String != v["turn"] as? String { s.notice = "" }
            s.state = v
            if let text = v["text"] as? String { s.text = text }
        case "message": s.text = v["text"] as? String ?? ""
        case "hookWaiting":
            guard let pending = s.sending, v["clientRequest"] as? String == pending.id,
                  v["turn"] as? String == pending.turn, s.state["turn"] as? String == pending.turn else { return }
            s.notice = "等工具结束或本轮收尾时交给 Codex"
        case "queued", "submitted", "hookWritten":
            guard let pending = s.sending, v["clientRequest"] as? String == pending.id else { return }
            if event == "hookWritten" && v["turn"] as? String != pending.turn { return }
            if s.draft == pending.text { s.draft = "" }
            s.sending = nil
            switch event {
            case "hookWritten":
                if s.state["turn"] as? String == pending.turn {
                    s.notice = v["hook"] as? String == "Stop" ? "已在本轮收尾时交回补充" : "已在工具结束时交回补充"
                }
            case "queued": s.notice = "已加入原会话队列"
            default: s.notice = "已提交"
            }
        case "error":
            if let id = v["clientRequest"] as? String, id == s.sending?.id { s.sending = nil }
            s.notice = v["message"] as? String ?? ""
        case "notice": s.notice = v["message"] as? String ?? ""
        case "card": s.cards.append(v)
        case "closed":
            if s.draft.isEmpty { forget(s) }
            else {
                s.sending = nil; s.state["reply"] = false; s.state["active"] = false
                s.state["phase"] = "closed"; s.notice = "会话已关闭，可复制草稿"
            }
        default: break
        }
        refresh()
    }

    func refresh() {
        objectWillChange.send()
        let card = selected?.cards.first
        let phase = selected?.state["phase"] as? String ?? ""
        var body = (selected?.text.isEmpty == false ? selected?.text : nil) ?? ""
        if let card {
            if let detail = card["detail"] as? PetCoreFrame, let data = try? JSONSerialization.data(withJSONObject: detail, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
                body = String(decoding: data, as: UTF8.self)
            } else if let cmd = card["command"] as? String {
                body = [card["cwd"] as? String, card["reason"] as? String, cmd].compactMap { $0 }.joined(separator: "\n")
            }
        }
        if bodyText.string != body { bodyText.string = body }
        visibleCard = card?["card"] as? String
        let labels = ["SessionStart":"已连接","UserPromptSubmit":"处理中","PostToolUse":"处理中","PermissionRequest":"命令审批","Stop":"已收尾","Interrupt":"已中断","working":"处理中","ready":"就绪","completed":"已完成","failed":"失败","interrupted":"已中断"]
        let caption = [selected?.state["cwd"] as? String, labels[phase], selected?.notice, globalNotice].compactMap { $0 }.filter { !$0.isEmpty }
        self.caption = caption.joined(separator:" · ")
        let active = selected?.state["active"] as? Bool == true
        updateImage(card != nil ? "waiting" : active ? "working" : "idle")
    }
    func respond(_ decision:String,session:Session,card:PetCoreFrame,id:String) {
        guard selected === session, visibleCard == id else { return }
        var answers = [String:String]()
        for item in card["questions"] as? [PetCoreFrame] ?? [] {
            if let key = item["id"] as? String { answers[key] = cardDrafts[id]?[key] ?? "" }
        }
        dispatch(["action":"answer","thread":session.thread,"turn":card["turn"] ?? NSNull(),
                  "card":id,"decision":decision,"answers":answers],session)
    }

    func dispatch(_ frame: PetCoreFrame, _ s: Session) {
        do { try s.channel.send(frame) }
        catch { s.sending = nil; s.notice = error.localizedDescription; refresh() }
    }
    func editDraft(_ text:String,in session:Session) {
        objectWillChange.send()
        session.draft = text
        if session.state["phase"] as? String == "closed", text.isEmpty { forget(session); refresh() }
    }
    @objc func reply() {
        guard let s = selected, canSend, (panel.firstResponder as? NSTextView)?.hasMarkedText() != true else { return }
        let id = UUID().uuidString
        objectWillChange.send()
        s.sending = (id, s.draft, s.state["turn"] as? String)
        dispatch(["action":s.supplementing ? "supplement" : "reply","clientRequest":id,"thread":s.thread,"turn":s.state["turn"] ?? NSNull(),"text":s.draft], s)
    }
    @objc func stop() {
        guard let s = selected else { return }
        dispatch(["action":"stop","thread":s.thread,"turn":s.state["turn"] ?? NSNull()], s)
    }
    func directory(_ title: String) -> URL? {
        let dialog = NSOpenPanel(); dialog.title = title; dialog.canChooseDirectories = true; dialog.canChooseFiles = false
        return dialog.runModal() == .OK ? dialog.url : nil
    }
    func newSession() { if let cwd = directory("选择独立会话的工作目录") { launch(["sidecar",cwd.path]) } }
    @objc func chooseSkin() {
        guard let folder = directory("选择含 idle.gif 的动画目录") else { return }
        guard NSImage(contentsOf: folder.appendingPathComponent("idle.gif")) != nil else {
            globalNotice = "目录中缺少可读取的 idle.gif"; refresh(); return
        }
        globalNotice = ""; skinURL = folder; lastSkin = nil; skinState = ""
        UserDefaults.standard.set(folder, forKey: "CodexPetSkinDirectory"); refresh()
    }
    func updateImage(_ state: String) {
        if skinState != state || skinURL != lastSkin {
            skinState = state; lastSkin = skinURL
            image.image = skinURL.flatMap { folder in NSImage(contentsOf: folder.appendingPathComponent(state + ".gif")) ?? NSImage(contentsOf: folder.appendingPathComponent("idle.gif")) }
                ?? NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: "会话")
        }
        image.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && panel.isVisible
    }
    @objc func hidden() { image.animates = false }
    @objc func motion() { updateImage(skinState) }
    @objc func show() { panel.makeKeyAndOrderFront(nil); updateImage(skinState) }
    @objc func closeSidecar() {
        guard let s = selected, s.state["source"] as? String == "sidecar" else { return }
        s.channel.close()
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(closeSidecar) {
            return selected?.state["source"] as? String == "sidecar" && selected?.state["active"] as? Bool != true && selected?.sending == nil
        }
        return true
    }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationWillTerminate(_ notification: Notification) { for c in channels.values { c.close() } }
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("用法：CodexPetBubble <codex-pet-core 路径>\n".utf8))
    exit(2)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let pet = Pet(binary: URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL)
app.delegate = pet
app.run()
