import SwiftUI

final class ComposerPanel:ContentCursorPanel {
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
}

// 临时窗口拥有自己的控件、显隐及鼠标监听；发送目标和会话草稿由 ChatInterface 协调。
final class ChatComposer: NSObject {
    let composer = ComposerPanel(contentRect:NSRect(x:0,y:0,width:540,height:420),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    lazy var composerMotion = BubbleMotion(window:composer)
    var composerVisible:Bool {composerMotion.presented}
    let composerEditor = MessageEditor()
    fileprivate let display = ComposerDisplay()
    private(set) var composerModel: ModelSelector!
    private let composerClose = BubbleCloseButton()
    private let preferences: PetPreferences
    private var closeButtonScreenMidX: CGFloat?
    private var localDismissMonitor: Any?, globalDismissMonitor: Any?
    var presentingFolderPicker = false
    var isPetInteraction:(NSEvent) -> Bool = { _ in false }
    private var composerInput: MessageInputBox!
    let composerInheritedSettings = ChatReadOnlyModelField()
    private var composerNew: ActionButton!
    private let folderAction = NSMenuItem()
    private var showingNewMenu = false
    private let conversationPicker = ConversationPicker()
    private let workspace = WorkspaceStatusView()
    private var host: NSHostingView<ComposerView>!
    private var previewID: String?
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
        composer.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+1); composer.contentMinSize = NSSize(width:540,height:420)
        composer.isOpaque = false; composer.backgroundColor = .clear; composer.hasShadow = true
        composer.isMovable = false; composer.isMovableByWindowBackground = false
        composer.hidesOnDeactivate = false
        composer.collectionBehavior.insert(.fullScreenNone)
        let c = BubbleBackgroundView(clipsToRoundedBounds:true)
        composer.contentView = c
        composerEditor.usesCompactContextMenu = true
        composerInput = ChatViewLayout.inputBox(composerEditor)
        composerClose.onClose = { [weak self] in self?.hideComposer() }
        composerModel = ModelSelector(models)
        composerNew = ActionButton(L10n.text(.conversation,"chatWindow.toolbar.label.2")) { [weak self] in self?.showNewMenu() }
        composerNew.image = NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
        composerNew.imagePosition = .imageTrailing
        conversationPicker.onSelect = { [weak self] in self?.onSelect($0) }
        workspace.onStatusChange = { [weak self] in self?.updateLayout() }
        workspace.onOpen = { [weak self] in self?.onOpenWorkspace($0) }
        host = NSHostingView(rootView:ComposerView(display:display,editor:composerInput,model:composerModel,inherited:composerInheritedSettings,
            conversationPicker:conversationPicker,workspace:workspace,closeControl:composerClose,newMenu:composerNew,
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
        updateLayout(force:true)
    }
    func showComposer() {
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
        if workspace.containsInteraction(at:point) || showingNewMenu || composer.frame.contains(point) || composerModel.containsInteraction(at:point,window:event.window) || conversationPicker.containsInteraction(at:point,window:event.window) {return}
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
        display.failure = nil
        updateLayout()
    }
    func showFailure(_ failure:AppFailure,busy:Bool, restore:@escaping () -> Void) {
        restoreFailure = restore
        display.failure = failure
        updateLayout()
    }
    func setStatus(_ text:String) { display.heading = text }
    func setSend(enabled:Bool,help:String) {
        if display.canSend != enabled { display.canSend = enabled }
        if display.shortcut != help { display.shortcut = help }
    }

    private func showNewMenu() {
        let menu = AccentMenuRows.menu(); menu.autoenablesItems = false
        let defaultItem = NSMenuItem(title:L10n.text(.conversation,"composer.defaultItem"),action:#selector(newDefault),keyEquivalent:""); defaultItem.target = self
        let same = NSMenuItem(title:L10n.text(.conversation,"composer.same"),action:#selector(newHere),keyEquivalent:""); same.target = self
        folderAction.target = self; folderAction.action = #selector(newElsewhere)
        menu.addItem(defaultItem); menu.addItem(same); menu.addItem(folderAction)
        showingNewMenu = true
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:composerNew.bounds.maxY+4),in:composerNew)
        showingNewMenu = false
        menu.removeItem(folderAction)
    }
    @objc private func newHere() {onNew()}
    @objc private func newDefault() {onNewDefault()}
    @objc private func newElsewhere() {onFolder()}

    func updateLayout(force:Bool = false) {
        guard (composerVisible || force),!sizing else {return}
        sizing = true
        defer { sizing = false }
        let previousSize = composerMotion.frame.size
        let model: ModelSummaryButton = display.state.kind == .project ? composerInheritedSettings : composerModel
        let availableScreen = (composer.screen ?? NSScreen.main)?.visibleFrame.width ?? 900
        let width = min(availableScreen, max(540, min(model.naturalLayoutWidth, 640) + 112 + (display.state.showsModelRetry ? 100 : 0)))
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
        let plain = MarkdownText.render(markdown,font:.systemFont(ofSize:12)).string.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ")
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
        display.state = state
        display.heading = state.composerTitle
        if display.fontSize != font.pointSize { display.fontSize = font.pointSize }
        composerEditor.update(font:font,editable:state.canEdit)
        composerModel.font = font
        composerInheritedSettings.font = font
        composerNew.configureFlexible(font:font)
        let external = state.kind == .project
        composerModel.isEnabled = state.canEdit && !external
        composerNew.isEnabled = state.runningTitle == nil && !state.readOnly
        folderAction.isEnabled = state.canEdit && !external
        folderAction.title = L10n.text(.conversation,state.conversation?.threadID == nil && state.conversation?.turns.isEmpty == true ? "composer.refresh.heading.2" : "composer.refresh.heading.3")
        conversationPicker.title = state.conversation?.title ?? L10n.text(.conversation,"composer.refresh.heading")
        conversationPicker.setHoverHelp(state.conversation?.title) { [weak conversationPicker] in conversationPicker?.hasTruncatedTitle == true }
        conversationPicker.conversations = choices
        workspace.update(conversation:state.conversation,executing:state.executing,visible:composerVisible)
        composerInheritedSettings.update(settings:state.modelSettings,conversation:state.conversation,notice:state.modelNote,hookModel:state.hookModel)
        setSend(enabled:state.canSend(models:composerModel.settings),help:preferences.sendShortcut.hint)
        updatePreview(state.conversation?.turns.max(by:{ $0.date < $1.date }))
    }
}
