import AppKit

final class FormButton: NSButton {
    let actionBlock: () -> Void
    init(_ title: String, _ block: @escaping () -> Void) {
        actionBlock = block
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .rounded
        target = self
        action = #selector(performAction)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func performAction() { actionBlock() }
}

final class Bubble: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class Session {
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

final class Pet: NSObject, NSApplicationDelegate, NSTextFieldDelegate, NSMenuItemValidation {
    let binary: URL
    let panel = Bubble(contentRect: NSRect(x: 0, y: 0, width: 460, height: 430),
                       styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                       backing: .buffered, defer: false)
    let image = NSImageView(), picker = NSPopUpButton(), bodyText = NSTextView()
    let form = NSStackView(), formScroll = NSScrollView(), composer = NSTextField()
    let notice = NSTextField(wrappingLabelWithString: "")
    lazy var projectHooks = ProjectHooksView(binary: binary)
    let sendButton = NSButton(title: "发送", target: nil, action: nil)
    let stopButton = NSButton(title: "停止", target: nil, action: nil)
    var channels: [UUID: CorePipe] = [:], sessions: [Session] = []
    var selected: Session?, visibleCard: String?, skinURL: URL?
    var cardDrafts: [String: [String: String]] = [:]
    var answerFields: [String: NSControl] = [:]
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
        image.widthAnchor.constraint(equalToConstant: 54).isActive = true
        image.heightAnchor.constraint(equalToConstant: 54).isActive = true
        picker.target = self; picker.action = #selector(selectSession)
        picker.setAccessibilityLabel("会话")
        let newButton = FormButton("新建会话…") { [weak self] in self?.newSession() }
        let header = NSStackView(views: [image, picker, newButton])
        header.alignment = .centerY
        bodyText.isEditable = false; bodyText.isSelectable = true
        bodyText.drawsBackground = false; bodyText.font = .systemFont(ofSize: NSFont.systemFontSize)
        bodyText.isVerticallyResizable = true; bodyText.textContainer?.widthTracksTextView = true
        bodyText.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.documentView = bodyText; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        form.orientation = .vertical; form.alignment = .leading; form.spacing = 6
        formScroll.documentView = form; formScroll.hasVerticalScroller = true; formScroll.drawsBackground = false
        form.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([form.leadingAnchor.constraint(equalTo: formScroll.contentView.leadingAnchor),
                                     form.topAnchor.constraint(equalTo: formScroll.contentView.topAnchor),
                                     form.widthAnchor.constraint(equalTo: formScroll.contentView.widthAnchor)])
        formScroll.heightAnchor.constraint(equalToConstant: 145).isActive = true
        composer.placeholderString = "回复所选会话"; composer.delegate = self
        sendButton.target = self; sendButton.action = #selector(reply)
        composer.target = self; composer.action = #selector(reply)
        stopButton.target = self; stopButton.action = #selector(stop)
        let bottom = NSStackView(views: [composer, sendButton, stopButton])
        let layout = NSStackView(views: [header, projectHooks, scroll, formScroll, notice, bottom])
        layout.orientation = .vertical; layout.alignment = .leading; layout.spacing = 8
        let content = NSView()
        panel.contentView = content
        content.addSubview(layout)
        layout.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([layout.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
                                     layout.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
                                     layout.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
                                     layout.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10)])
        for view in [header,projectHooks,scroll,formScroll,notice,bottom] {view.widthAnchor.constraint(equalTo: layout.widthAnchor).isActive = true}
        notice.textColor = .secondaryLabelColor; notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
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
        picker.removeAllItems()
        for s in sessions { picker.addItem(withTitle: (s.cards.isEmpty ? "" : "● ") + s.title) }
        if let s = selected, let i = sessions.firstIndex(where: { $0 === s }) { picker.selectItem(at: i) }
        if sessions.isEmpty { picker.addItem(withTitle: "等待会话") }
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
        let id = card?["card"] as? String
        if id != visibleCard {
            if let old = visibleCard, sessions.contains(where: { $0.cards.contains { $0["card"] as? String == old } }) { cardDrafts[old] = answers() }
            visibleCard = id
            rebuild(card)
        }
        formScroll.isHidden = card == nil
        let labels = ["SessionStart":"已连接","UserPromptSubmit":"处理中","PostToolUse":"处理中","PermissionRequest":"命令审批","Stop":"已收尾","Interrupt":"已中断","working":"处理中","ready":"就绪","completed":"已完成","failed":"失败","interrupted":"已中断"]
        let caption = [selected?.state["cwd"] as? String, labels[phase], selected?.notice, globalNotice].compactMap { $0 }.filter { !$0.isEmpty }
        notice.stringValue = caption.joined(separator: " · ")
        if composer.stringValue != (selected?.draft ?? "") { composer.stringValue = selected?.draft ?? "" }
        let canReply = selected?.state["reply"] as? Bool == true
        composer.isEnabled = canReply || !(selected?.draft.isEmpty ?? true)
        sendButton.title = selected?.supplementing == true ? "补一句" : "发送"
        sendButton.isEnabled = canReply && selected?.sending == nil && !composer.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        stopButton.isHidden = selected?.state["source"] as? String != "sidecar"
        stopButton.isEnabled = selected?.state["active"] as? Bool == true
        let active = selected?.state["active"] as? Bool == true
        updateImage(card != nil ? "waiting" : active ? "working" : "idle")
    }
    func answers() -> [String: String] {
        var data = [String: String]()
        for (id, control) in answerFields {
            if let pick = control as? NSPopUpButton { data[id] = pick.selectedItem?.representedObject as? String ?? "" }
            else { data[id] = control.stringValue }
        }
        return data
    }
    func rebuild(_ card: PetCoreFrame?) {
        for view in form.arrangedSubviews { form.removeArrangedSubview(view); view.removeFromSuperview() }
        answerFields.removeAll()
        guard let card, let s = selected, let id = card["card"] as? String else { return }
        let actions = NSStackView()
        func button(_ title: String, _ decision: String) {
            actions.addArrangedSubview(FormButton(title) { [weak self, weak s] in
                guard let self, let s, self.selected === s, self.visibleCard == id else { return }
                self.dispatch(["action":"answer","thread":s.thread,"turn":card["turn"] ?? NSNull(),
                               "card":id,"decision":decision,"answers":self.answers()], s)
            })
        }
        if card["kind"] as? String == "question" {
            for q in card["questions"] as? [PetCoreFrame] ?? [] {
                guard let key = q["id"] as? String else { continue }
                let label = NSTextField(wrappingLabelWithString: q["question"] as? String ?? "")
                form.addArrangedSubview(label); label.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
                let options = q["options"] as? [PetCoreFrame] ?? []
                let saved = cardDrafts[id]?[key] ?? ""
                let input: NSControl
                if options.isEmpty { let field = NSTextField(); field.stringValue = saved; input = field }
                else if q["isOther"] as? Bool == true {
                    let combo = NSComboBox()
                    combo.addItems(withObjectValues: options.compactMap { $0["label"] as? String })
                    combo.stringValue = saved; input = combo
                } else {
                    let pick = NSPopUpButton()
                    pick.addItem(withTitle: "选择答案")
                    for option in options {
                        guard let title = option["label"] as? String else {continue}
                        pick.addItem(withTitle: title); pick.lastItem?.representedObject = title
                        pick.lastItem?.toolTip = option["description"] as? String
                    }
                    if !saved.isEmpty {pick.selectItem(withTitle: saved)}
                    input = pick
                }
                input.setAccessibilityLabel(label.stringValue)
                form.addArrangedSubview(input); input.widthAnchor.constraint(equalTo: form.widthAnchor).isActive = true
                answerFields[key] = input
            }
            button("提交答案", "answer"); button("跳过", "cancel")
        } else {
            let allowed = card["allowed"] as? [String] ?? ["allow","deny","host"]
            for (key,title) in [("allow","允许这一次"),("deny","拒绝"),("host","交回 Codex"),("cancel","中断")] where allowed.contains(key) { button(title,key) }
        }
        form.addArrangedSubview(actions)
    }

    func dispatch(_ frame: PetCoreFrame, _ s: Session) {
        do { try s.channel.send(frame) }
        catch { s.sending = nil; s.notice = error.localizedDescription; refresh() }
    }
    func controlTextDidChange(_ obj: Notification) {
        selected?.draft = composer.stringValue
        if let s = selected, s.state["phase"] as? String == "closed", s.draft.isEmpty {
            forget(s); refresh(); return
        }
        sendButton.isEnabled = selected?.state["reply"] as? Bool == true && selected?.sending == nil && !composer.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    @objc func selectSession() {
        let index = picker.indexOfSelectedItem
        guard sessions.indices.contains(index) else {return}
        selected = sessions[index]; refresh()
    }
    @objc func reply() {
        guard let s = selected, sendButton.isEnabled, (composer.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        let id = UUID().uuidString
        s.sending = (id, composer.stringValue, s.state["turn"] as? String); sendButton.isEnabled = false
        dispatch(["action":s.supplementing ? "supplement" : "reply","clientRequest":id,"thread":s.thread,"turn":s.state["turn"] ?? NSNull(),"text":composer.stringValue], s)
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
