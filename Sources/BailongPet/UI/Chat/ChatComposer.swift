import SwiftUI

final class ComposerPanel:ContentCursorPanel {
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
}

// 临时窗口拥有自己的控件、显隐及鼠标监听；发送目标和会话草稿由 ChatInterface 协调。
final class ChatComposer: NSObject {
    let composer = ComposerPanel(contentRect:NSRect(x:0,y:0,width:ComposerDisplay.preferredWidth,height:420),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    lazy var composerMotion = BubbleMotion(window:composer)
    var composerVisible:Bool {composerMotion.presented}
    let composerEditor = MessageEditor()
    fileprivate let display = ComposerDisplay()
    private(set) var composerModel: ModelSelector!
    private let preferences: PetPreferences
    private var closeButtonScreenMidX: CGFloat?
    private var localDismissMonitor: Any?, globalDismissMonitor: Any?
    var presentingFolderPicker = false
    var isPetInteraction:(NSEvent) -> Bool = { _ in false }
    private var composerInput: MessageInputBox!
    let composerInheritedSettings = ChatReadOnlyModelField()
    private let conversationPicker = ConversationPicker()
    private let workspace = WorkspaceStatusView()
    private var host: NSHostingView<ComposerView>!
    private var previewID: String?
    private var pendingRefresh: (font: NSFont, state: ChatInputState, choices: () -> [Conversation])?
    private var pendingStatus: String?
    private var restoreFailure: (() -> Void)?
    private var sizing = false
    var onOpenWorkspace:(URL) -> Void = {_ in}
    var onMode:(ConversationKind) -> Void = {_ in}, onSelect:(String) -> Void = {_ in}
    var onStop:() -> Void = {}, onCheck:() -> Void = {}
    var onOpenCodex:() -> Void = {}, onRetrySettings:() -> Void = {}
    var onSubmit:(String?) -> Void = {_ in}
    var onFolder:() -> Void = {}, onNew:() -> Void = {}, onHistory:() -> Void = {}, onHide:() -> Void = {}
    var onNewDefault:() -> Void = {}
    var onLayoutSizeChange:() -> Void = {}
    init(models:ChatModelSettings,preferences:PetPreferences = .shared) {
        self.preferences = preferences
        super.init()
        composer.tracksContentCursor = true; composer.acceptsMouseMovedEvents = true
        composer.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+1)
        composer.contentMinSize = NSSize(width:ComposerDisplay.preferredWidth,height:420)
        composer.isOpaque = false; composer.backgroundColor = .clear; composer.hasShadow = true
        composer.isMovable = false; composer.isMovableByWindowBackground = false
        composer.hidesOnDeactivate = false
        composer.collectionBehavior.insert(.fullScreenNone)
        let c = BubbleBackgroundView(clipsToRoundedBounds:true)
        composer.contentView = c
        composerEditor.usesCompactContextMenu = true
        composerInput = ChatViewLayout.inputBox(composerEditor)
        composerModel = ModelSelector(models)
        conversationPicker.onSelect = { [weak self] in self?.onSelect($0) }
        workspace.onStatusChange = { [weak self] in self?.updateLayout() }
        workspace.onOpen = { [weak self] in self?.onOpenWorkspace($0) }
        host = NSHostingView(rootView:ComposerView(display:display,editor:composerInput,model:composerModel,inherited:composerInheritedSettings,
            conversationPicker:conversationPicker,workspace:workspace,close:{ [weak self] in self?.hideComposer() },
            newDefault:{ [weak self] in self?.onNewDefault() },newHere:{ [weak self] in self?.onNew() },newElsewhere:{ [weak self] in self?.onFolder() },
            chooseMode:{ [weak self] kind in
                guard let self else {return}
                self.onMode(kind)
                self.composer.makeFirstResponder(self.composerEditor)
            }, restore:{ [weak self] in
                guard let self else {return}
                let restore = self.restoreFailure
                self.clearFailure()
                restore?()
            },retry:{ [weak self] in self?.onRetrySettings() },history:{ [weak self] in self?.onHistory() },
            codex:{ [weak self] in self?.onOpenCodex() },stop:{ [weak self] in self?.onStop() },
            check:{ [weak self] in self?.onCheck() },send:{ [weak self] nextTurnAfter in self?.onSubmit(nextTurnAfter) }))
        host.frame = c.body.bounds
        host.autoresizingMask = [.width,.height]
        c.body.addSubview(host)
        composerEditor.onTextChange = { [weak self] in self?.updateLayout() }
        composerModel.onSummaryChange = { [weak self] in self?.updateLayout() }
        composerEditor.send = { [weak self] in
            guard let self else {return}
            self.onSubmit(self.display.state.nextTurnAfter)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(closeButtonPreferenceChanged(_:)),
                                               name:PetPreferences.didChange,object:preferences)
        refreshCloseButtonPosition()
    }
    func move(to origin:NSPoint,screenFrame:CGRect? = nil) {
        composerMotion.move(to:origin)
        closeButtonScreenMidX = (screenFrame ?? composer.screen?.visibleFrame)?.midX
        refreshCloseButtonPosition()
    }
    @objc private func closeButtonPreferenceChanged(_ note:Notification) {
        guard (note.userInfo?["keys"] as? [String])?.contains(BubbleCloseButtonPosition.key) == true else {return}
        refreshCloseButtonPosition()
    }
    private func refreshCloseButtonPosition() {
        let onRight = preferences.bubbleCloseButtonPosition.isOnRight(
            windowMidX:composerMotion.frame.midX,screenMidX:closeButtonScreenMidX,wasOnRight:display.closeOnRight)
        if display.closeOnRight != onRight { display.closeOnRight = onRight }
    }
    func prepareLayout() {
        applyPendingRefreshIfNeeded()
        updateLayout(force:true)
    }
    func showComposer() {
        applyPendingRefreshIfNeeded()
        updateLayout(force:true)
        composerMotion.show(key:true)
        workspace.update(conversation:display.state.conversation,executing:display.state.executing,visible:true)
        composer.makeFirstResponder(composerEditor)
        stopDismissMonitoring()
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown,.rightMouseDown,.otherMouseDown]
        localDismissMonitor = NSEvent.addLocalMonitorForEvents(matching:clicks) { [weak self] event in
            self?.dismissComposerIfOutside(event); return event
        }
        globalDismissMonitor = NSEvent.addGlobalMonitorForEvents(matching:clicks) { [weak self] event in
            self?.dismissComposerIfOutside(event)
        }
    }
    func hideComposer() {
        workspace.deactivate()
        stopDismissMonitoring(); composerModel.closeChoices(); conversationPicker.close(restoreFocus:false); composerMotion.hide(); onHide()
    }
    private func dismissComposerIfOutside(_ event: NSEvent) {
        guard composerVisible, !presentingFolderPicker, composer.attachedSheet == nil else{return}
        let point = NSEvent.mouseLocation
        conversationPicker.dismissIfOutside(at:point,window:event.window)
        if isPetInteraction(event) {return}
        let trackingMenu = event.window.map { $0.level >= .popUpMenu } ?? false
        if workspace.containsInteraction(at:point) || trackingMenu || composer.frame.contains(point) || composerModel.containsInteraction(at:point,window:event.window) || conversationPicker.containsInteraction(at:point,window:event.window) {return}
        hideComposer()
    }
    private func stopDismissMonitoring() {
        if let localDismissMonitor {NSEvent.removeMonitor(localDismissMonitor)}
        if let globalDismissMonitor {NSEvent.removeMonitor(globalDismissMonitor)}
        localDismissMonitor = nil; globalDismissMonitor = nil
    }
    deinit {stopDismissMonitoring()}
    func clearFailure() {
        restoreFailure = nil
        if display.failure != nil { display.failure = nil }
        updateLayout()
    }
    func showFailure(_ failure:AppFailure,busy:Bool, restore:@escaping () -> Void) {
        restoreFailure = restore
        display.failure = failure
        updateLayout()
    }
    func setStatus(_ text:String) {
        if !composerVisible && pendingRefresh != nil {
            pendingStatus = text
            return
        }
        if display.heading != text { display.heading = text }
    }
    func setSend(enabled:Bool,help:String) {
        if display.canSend != enabled { display.canSend = enabled }
        if display.shortcut != help { display.shortcut = help }
    }

    func updateLayout(force:Bool = false) {
        guard (composerVisible || force),!sizing else {return}
        sizing = true
        defer { sizing = false }
        let previousSize = composerMotion.frame.size
        let model: ModelSummary = display.state.kind == .project ? composerInheritedSettings : composerModel
        let availableScreen = (composer.screen ?? NSScreen.main)?.visibleFrame.width ?? 900
        let width = min(availableScreen, ComposerDisplay.preferredWidth)
        if display.width != width { display.width = width }
        let available = max(100,width-32-80-(display.state.showsModelRetry ? 100 : 0))
        let note = display.state.note
        let eligible = display.state.conversation != nil && !note.contains(where: { $0.isNewline }) && !note.isEmpty
        let noteWidth = eligible ? ceil((note as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11)]).width) + 4 : 0
        let layout = ModelSummaryLayout.arrange(available:available, statusWidth:noteWidth, desiredModelWidth:model.naturalLayoutWidth)
        model.maximumLayoutWidth = min(available,layout.modelWidth)
        if display.inlineStatus != layout.statusInline { display.inlineStatus = layout.statusInline }
        if display.modelWidth != model.layoutWidth { display.modelWidth = model.layoutWidth }
        let height = min(260,max(140,composerInput.contentHeight.rounded(.up)))
        if display.inputHeight != height { display.inputHeight = height }
        host.setFrameSize(NSSize(width:width,height:host.frame.height))
        host.layoutSubtreeIfNeeded()
        let size = NSSize(width:width,height:host.fittingSize.height.rounded(.up))
        composer.contentMinSize = NSSize(width:width,height:min(size.height,420))
        if previousSize != size { composerMotion.resize(to:size); onLayoutSizeChange() }
    }

    private func updatePreview(_ turn:Turn?) {
        let identity = turn?.bodyReference.id ?? ""
        if identity == previewID {return}
        previewID = identity
        let body = turn?.bodyReference.value()
        let markdown = body.map { $0.final.isEmpty ? $0.messages : $0.final } ?? ""
        let plain = MarkdownText.render(markdown,font:.systemFont(ofSize:12),renderFormulas:false).string.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
        display.preview = plain.isEmpty ? "" : L10n.text(.conversation,"composerControls.update.text.8") + String(plain.prefix(180)) + (plain.count > 180 ? "…" : "")
        display.previewHelp = String(plain.prefix(200)) + (plain.count > 200 ? "..." : "")
    }
    func refreshTurn(_ turn:Turn,in conversation:Conversation,editsChanged:Bool) {
        let wasEmpty = display.preview.isEmpty
        updatePreview(turn)
        if editsChanged {workspace.update(conversation:conversation,executing:true,visible:true)}
        if wasEmpty != display.preview.isEmpty {updateLayout()}
    }
    func refresh(font:NSFont,state:ChatInputState,choices:@escaping () -> [Conversation]) {
        pendingStatus = nil
        guard composerVisible else {
            pendingRefresh = (font, state, choices)
            return
        }
        pendingRefresh = nil
        applyRefresh(font:font,state:state,choices:choices)
    }
    private func applyPendingRefreshIfNeeded() {
        if let pending = pendingRefresh {
            pendingRefresh = nil
            applyRefresh(font:pending.font,state:pending.state,choices:pending.choices)
            if let pendingStatus {
                self.pendingStatus = nil
                if display.heading != pendingStatus { display.heading = pendingStatus }
            }
            return
        }
        if display.state.conversation != nil {
            updatePreview(display.state.conversation?.turns.max(by:{ $0.date < $1.date }))
        }
    }
    private func applyRefresh(font:NSFont,state:ChatInputState,choices:@escaping () -> [Conversation]) {
        display.state = state
        if display.heading != state.composerTitle { display.heading = state.composerTitle }
        if display.fontSize != font.pointSize { display.fontSize = font.pointSize }
        composerEditor.update(font:font,editable:state.canEdit)
        composerEditor.placeholder = state.kind == .project ? L10n.text(.conversation,"chatWindow.refresh.text.2") : preferences.fixedText(L10n.text(.dialogue,"dialogue.composerPlaceholder"))
        composerModel.font = font
        composerInheritedSettings.font = font
        let external = state.kind == .project
        composerModel.isEnabled = state.canEdit && !external
        conversationPicker.conversations = choices
        workspace.update(conversation:state.conversation,executing:state.executing,visible:composerVisible)
        composerInheritedSettings.update(settings:state.modelSettings,conversation:state.conversation,notice:state.modelNote,hookModel:state.hookModel)
        let hint = preferences.sendShortcut.hint
        setSend(enabled:state.canSend(models:composerModel.settings),help:hint)
        composerEditor.setAccessibilityHelp(hint)
        updatePreview(state.conversation?.turns.max(by:{ $0.date < $1.date }))
    }
}
