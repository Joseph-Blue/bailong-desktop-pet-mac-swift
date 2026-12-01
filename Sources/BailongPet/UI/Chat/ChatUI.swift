import SwiftUI

final class HistoryWindow: NSWindow {
    private var restoredFrame:NSRect?
    override func zoom(_ sender:Any?) {
        guard let area = screen?.visibleFrame else {return}
        if frame.equalTo(area),let restoredFrame {setFrame(restoredFrame,display:true,animate:!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion); self.restoredFrame = nil}
        else {restoredFrame = frame; setFrame(area,display:true,animate:!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)}
    }
    var focusSearch: () -> Void = {}
    var nextMatch: (Bool) -> Void = {_ in}
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command,.shift,.option,.control])
        if modifiers == .command && event.charactersIgnoringModifiers?.lowercased() == "f" {focusSearch(); return true}
        if (modifiers == .command || modifiers == [.command,.shift]) && event.charactersIgnoringModifiers?.lowercased() == "g" {
            nextMatch(modifiers.contains(.shift)); return true
        }
        return super.performKeyEquivalent(with:event)
    }
}
final class ChatInterface: NSObject, NSWindowDelegate, NSToolbarDelegate, NSToolbarItemValidation {
    private let composerView:ChatComposer
    var composer:ComposerPanel {composerView.composer}
    var composerEditor:MessageEditor {composerView.composerEditor}
    func setComposerStatus(_ text:String) { composerView.setStatus(text) }
    var composerVisible:Bool {composerView.composerVisible}
    var composerFrame:NSRect {composerView.composerMotion.frame}
    func moveComposer(to origin:NSPoint,screenFrame:CGRect? = nil) {composerView.move(to:origin,screenFrame:screenFrame)}
    let history = HistoryWindow(contentRect:NSRect(x:0,y:0,width:1100,height:850),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    let historyEditor = MessageEditor(), transcript = MessageTextView()
    private let historySplit = NSSplitViewController()
    private var historyDetailItem: NSSplitViewItem!
    private let detailState = HistoryDetailState()
    private let sidebarState = HistorySidebarState()
    private let workspaceStatus = WorkspaceStatusView()
    func setHistoryStatus(_ text: String) { detailState.status = text; detailState.statusHelp = text }
    let models: ChatModelSettings
    let composerModels = ChatModelSettings()
    private(set) var historyModel: ModelSelector!
    private var conversationSource = [Conversation]()
    private var order = ConversationOrder()
    var conversations: [Conversation] {order.conversations}
    private(set) var visibleConversations: [Conversation] = []
    let searchField = NSSearchField()
    private var searchItem: NSSearchToolbarItem?
    private var snippets = [String:String]()
    private var findMatches = [NSRange](), matchIndex = 0
    private var searching: Bool {!searchField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    var onOpenWorkspace:(URL) -> Void = {_ in}
    var onGoCodex: () -> Void = {}
    var onComposerHistory:() -> Void = {}
    var onRetrySettings:(ChatEntry) -> Void = {_ in}
    var onCheckDelivery: (String,ChatEntry) -> Void = {_,_ in}
    var onRename: (String,String) -> Void = {_,_ in}
    var onSyncTitle: (String) -> Void = {_ in}
    var onDelete: (String) -> Void = {_ in}
    var selected: String?
    var onSelect: (String) -> Void = { _ in }, onSubmit: (String,String,ChatEntry,String?) -> Void = { _,_,_,_ in }
    var onStop:(String) -> Void = {_ in}, onNew:(ChatEntry) -> Void = {_ in}, onFolder:(ChatEntry) -> Void = {_ in}
    var onNewDefault:(ChatEntry) -> Void = {_ in}
    var onComposerSelect:(String) -> Void = {_ in}, onMode:(ConversationKind) -> Void = {_ in}
    var onReleaseHistory:() -> Void = {}
    var onHistoryPage:(Conversation,[Turn]) -> Void = {_,_ in}
    var onHide: () -> Void = {}, onOpenHistory: () -> Void = {}, onRevealFolder: () -> Void = {}
    var onComposerResize:() -> Void {
        get {composerView.onLayoutSizeChange}
        set {composerView.onLayoutSizeChange = newValue}
    }
    var presentingFolderPicker:Bool {get {composerView.presentingFolderPicker} set {composerView.presentingFolderPicker = newValue}}
    var isPetInteraction:(NSEvent) -> Bool {get {composerView.isPetInteraction} set {composerView.isPetInteraction = newValue}}
    private var historyInput: MessageInputBox!
    private var inputStates = [ChatEntry:ChatInputState]()
    private let drafts = ChatDraftCache()
    func targetKey(_ entry:ChatEntry) -> String? {drafts.target(entry)}
    func modelSettings(_ entry:ChatEntry) -> ChatModelSettings {entry == .composer ? composerModels : models}
    private func editor(_ entry:ChatEntry) -> MessageEditor {entry == .composer ? composerEditor : historyEditor}
    private let inheritedSettings = ChatReadOnlyModelField()
    private var historyPlaceholder: String {PetPreferences.shared.fixedText(L10n.text(.dialogue,"dialogue.continueHistory"))}
    private var renderedTranscriptSignature = [String]()
    private var historyPage = HistoryPageWindow()
    private var pageConversation:String?, pageQuery:String?
    private var renderedPageStart:Int?
    private var renderedConversation: String?
    private let transcriptRenderer = TranscriptRenderer()
    var busy = false
    private var searchDataSignature = [String]()
    override convenience init() {self.init(models:ChatModelSettings())}
    init(models: ChatModelSettings,preferences:PetPreferences = .shared) {
        self.models = models; composerView = ChatComposer(models:composerModels,preferences:preferences)
        super.init()
        history.collectionBehavior.insert(.fullScreenNone)
        composer.title = ""; history.title = PetPreferences.productName+L10n.text(.conversation,"chatWindow.heading")
        for w in [composer as NSWindow,history] {w.isReleasedWhenClosed = false; w.delegate = self}
        history.contentMinSize = NSSize(width:760,height:600)
        composerView.onSubmit = { [weak self] nextTurnAfter in
            guard let self else {return}
            self.submit(self.composerEditor,nextTurnAfter:nextTurnAfter)
        }
        composerView.onOpenWorkspace = { [weak self] url in self?.onOpenWorkspace(url) }
        composerView.onFolder = { [weak self] in self?.onFolder(.composer) }
        composerView.onNew = { [weak self] in self?.onNew(.composer) }
        composerView.onNewDefault = { [weak self] in self?.onNewDefault(.composer) }
        composerView.onMode = { [weak self] mode in self?.onMode(mode) }
        composerView.onSelect = { [weak self] key in self?.onComposerSelect(key) }
        composerView.onStop = { [weak self] in self?.stopTarget(.composer) }
        composerView.onCheck = { [weak self] in self?.checkTarget(.composer) }
        composerView.onHistory = { [weak self] in self?.onComposerHistory() }
        composerView.onOpenCodex = { [weak self] in CodexConnection.openConversation(self?.inputStates[.composer]?.conversation?.threadID) }
        composerView.onRetrySettings = { [weak self] in self?.onRetrySettings(.composer) }
        composerView.onHide = { [weak self] in self?.onHide() }
        history.styleMask.insert(.fullSizeContentView)
        let right = NSView()
        let navigation = NSHostingController(rootView: HistorySidebar(
            state: sidebarState,
            select: { [weak self] in self?.onSelect($0) },
            revealMatch: { [weak self] in self?.revealSearchResult() },
            rename: { [weak self] in self?.renameConversation($0) },
            sync: { [weak self] in self?.onSyncTitle($0) },
            delete: { [weak self] in self?.confirmDeleteConversation($0) }
        ))
        let destination = NSViewController(); destination.view = right
        let sidebarItem = NSSplitViewItem(sidebarWithViewController:navigation)
        sidebarItem.minimumThickness = 180; sidebarItem.maximumThickness = 340; sidebarItem.canCollapse = true; sidebarItem.allowsFullHeightLayout = true
        historyDetailItem = NSSplitViewItem(viewController:destination); historyDetailItem.minimumThickness = 520
        historySplit.addSplitViewItem(sidebarItem); historySplit.addSplitViewItem(historyDetailItem); historySplit.splitView.dividerStyle = .thin
        history.contentViewController = historySplit
        let toolbar = NSToolbar(identifier:L10n.text(.conversation,"chatWindow.toolbar")); toolbar.delegate = self; toolbar.displayMode = .iconOnly
        history.toolbar = toolbar; history.toolbarStyle = .unified
        history.focusSearch = { [weak self] in self?.focusHistorySearch() }
        history.nextMatch = { [weak self] backwards in self?.navigateMatch(backwards ? -1 : 1) }
        historySplit.splitView.setPosition(240,ofDividerAt:0)
        transcript.isEditable = false; transcript.isSelectable = true
        transcript.onContentLayoutChange = { [weak self] in self?.updateSearchHighlights(reveal:false) }
        let reading = ChatViewLayout.editorScroll(transcript); reading.drawsBackground = false
        history.acceptsMouseMovedEvents = true
        // 保留 TextKit 行内留白，使实际文字起点与顶部信息行同为 24pt。
        transcript.textContainerInset = NSSize(width:24-(transcript.textContainer?.lineFragmentPadding ?? 0),height:14)
        reading.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self,selector:#selector(historyScrolled(_:)),name:NSView.boundsDidChangeNotification,object:reading.contentView)
        historyEditor.placeholder = historyPlaceholder
        historyEditor.usesCompactContextMenu = true
        historyInput = ChatViewLayout.inputBox(historyEditor)
        historyModel = ModelSelector(models)
        historyModel.onSummaryChange = { [weak self] in self?.layoutHistoryModel() }
        workspaceStatus.onOpen = { [weak self] in self?.onOpenWorkspace($0) }
        let host = NSHostingView(rootView: HistoryDetailView(state:detailState, transcript:reading, editor:historyInput,
            workspace:workspaceStatus, model:historyModel, inherited:inheritedSettings,
            match:{ [weak self] in self?.navigateMatch($0) }, page:{ [weak self] in self?.moveHistoryPage($0) },
            retry:{ [weak self] in self?.onRetrySettings(.history) }, stop:{ [weak self] in self?.stopTarget(.history) },
            check:{ [weak self] in self?.checkTarget(.history) }, send:{ [weak self] nextTurnAfter in
                guard let self else {return}
                self.submit(self.historyEditor,nextTurnAfter:nextTurnAfter)
            }))
        right.addSubview(host)
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([host.topAnchor.constraint(equalTo:right.safeAreaLayoutGuide.topAnchor),
            host.leadingAnchor.constraint(equalTo:right.leadingAnchor),host.trailingAnchor.constraint(equalTo:right.trailingAnchor),
            host.bottomAnchor.constraint(equalTo:right.bottomAnchor)])
        historyEditor.onTextChange = { [weak self] in self?.resizeHistoryInput() }
        historyEditor.send = { [weak self] in
            guard let self else {return}
            self.submit(self.historyEditor,nextTurnAfter:self.inputStates[.history]?.nextTurnAfter)
        }
        updateShortcuts()
        if !history.setFrameUsingName("BailongHistory") {
            if let screen = NSScreen.main {
                history.setContentSize(NSSize(width:min(1100,screen.visibleFrame.width-80),height:min(850,screen.visibleFrame.height-100)))
            }
            history.center()
        }
        history.setFrameAutosaveName("BailongHistory")
        NotificationCenter.default.addObserver(self,selector:#selector(accentChanged),name:AppAccent.didChange,object:nil)
        for settings in [models,composerModels] {
            NotificationCenter.default.addObserver(self,selector:#selector(updateShortcuts),name:ChatModelSettings.changed,object:settings)
        }
        NotificationCenter.default.addObserver(self,selector:#selector(updateShortcuts),name:PetPreferences.didChange,object:nil)
    }
    @objc private func updateShortcuts() {
        let shortcut = PetPreferences.shared.sendShortcut
        for entry in [ChatEntry.composer,.history] {
            let state = inputStates[entry] ?? ChatInputState()
            let hint = shortcut.hint
            let enabled = state.canSend(models:modelSettings(entry))
            if entry == .composer {
                composerView.setSend(enabled:enabled,help:hint)
            } else {
                if detailState.shortcut != hint { detailState.shortcut = hint }
                if detailState.canSend != enabled { detailState.canSend = enabled }
            }
            editor(entry).setAccessibilityHelp(hint)
        }
    }
    private func stopTarget(_ entry:ChatEntry) {
        guard let state = inputStates[entry],state.ownsRunningTask || state.desktopPreparing,!state.stopping,let key = state.conversation?.key else {return}
        onStop(key)
    }
    private func checkTarget(_ entry:ChatEntry) {
        guard let state = inputStates[entry],state.unconfirmed,let key = state.conversation?.key else {return}
        onCheckDelivery(key,entry)
    }

    func prepareComposer() {composerView.prepareLayout()}
    func showComposer() {composerView.showComposer()}
    func hideComposer() {composerView.hideComposer()}
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("history-sidebar"),.init("history-divider"),.init("new"),.init("folder"),.space,.init("codex"),.init("reveal"),.space,.init("delete"),.flexibleSpace,.init("search")] }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {toolbarAllowedItemIdentifiers(toolbar)}
    func toolbar(_ toolbar: NSToolbar,itemForItemIdentifier id: NSToolbarItem.Identifier,willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        if id.rawValue == "search" {
            let item = NSSearchToolbarItem(itemIdentifier:id)
            searchField.placeholderString = L10n.text(.conversation,"chatWindow.toolbar.text"); searchField.setAccessibilityLabel(L10n.text(.conversation,"chatWindow.toolbar.text.2"))
            searchField.sendsSearchStringImmediately = true; searchField.target = self; searchField.action = #selector(searchHistory)
            item.searchField = searchField; item.label = L10n.text(.conversation,"chatWindow.toolbar.text"); item.preferredWidthForSearchField = 220
            searchItem = item
            return item
        }
        if id.rawValue == "history-divider" {return NSTrackingSeparatorToolbarItem(identifier:id,splitView:historySplit.splitView,dividerIndex:0)}
        let item = NSToolbarItem(itemIdentifier:id); item.target = self; item.isBordered = true
        switch id.rawValue {
        case "history-sidebar":
            item.label = L10n.text(.conversation,"chatWindow.toolbar.label"); item.image = NSImage(systemSymbolName:"sidebar.left",accessibilityDescription:item.label)
            item.target = historySplit; item.action = #selector(NSSplitViewController.toggleSidebar(_:))
        case "new": item.label = L10n.text(.conversation,"chatWindow.toolbar.label.2"); item.image = NSImage(systemSymbolName:"square.and.pencil",accessibilityDescription:item.label); item.action = #selector(newChat)
        case "folder": item.label = L10n.text(.conversation,"chatWindow.toolbar.label.3"); item.image = NSImage(systemSymbolName:"folder",accessibilityDescription:item.label); item.action = #selector(chooseFolder)
        case "codex": item.label = ChatInputState.jumpToCodexTitle; item.image = AppIcons.openAI; item.action = #selector(goCodex)
        case "delete": item.label = L10n.text(.conversation,"chatWindow.toolbar.label.4"); item.image = NSImage(systemSymbolName:"trash",accessibilityDescription:item.label); item.action = #selector(deleteSelectedConversation)
        case "reveal": item.label = L10n.text(.conversation,"chatWindow.toolbar.label.5"); item.image = AppIcons.finder; item.action = #selector(revealFolder)
        default: return nil
        }
        item.paletteLabel = item.label; item.installHoverHelp()
        return item
    }
    func validateToolbarItem(_ item:NSToolbarItem) -> Bool {
        if item.itemIdentifier.rawValue == "delete" {return inputStates[.history]?.readOnly != true && conversations.contains(where:{$0.key == selected})}
        return true
    }
    @objc private func deleteSelectedConversation() {
        guard let selected,inputStates[.history]?.readOnly != true else {return}
        confirmDeleteConversation(selected)
    }
    private func resizeHistoryInput() {
        guard let historyInput else {return}
        let height = min(160,max(76,historyInput.contentHeight.rounded(.up)))
        if detailState.inputHeight != height { detailState.inputHeight = height }
    }
    private func layoutHistoryModel() {
        guard history.isVisible && !history.isMiniaturized else {return}
        let model: ModelSummaryButton = detailState.actions.external ? inheritedSettings : historyModel
        let width = model.layoutWidth
        if width != detailState.modelWidth { detailState.modelWidth = width }
        var titles = [ChatInputState.sendTitle(nextTurnAfter:detailState.actions.nextTurnAfter)]
        if let stop = detailState.actions.stopTitle { titles.append(stop) }
        if detailState.actions.check { titles.append(L10n.text(.conversation,"chatWindow.button.3")) }
        if detailState.actions.canRetry { titles.append(L10n.text(.conversation,"chatController.reportHistoryReadFailure.actionTitle")) }
        let actionWidth = titles.reduce(CGFloat.zero) { $0 + ($1 as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:13)]).width + 32 }
        let detailWidth = max(520,width + actionWidth + 12 * CGFloat(titles.count + 1) + 40)
        historyDetailItem.minimumThickness = detailWidth
        let historyWidth = max(800,detailWidth+180)
        history.contentMinSize = NSSize(width:historyWidth,height:600)
        if let content = history.contentView, content.bounds.width < historyWidth {history.setContentSize(NSSize(width:historyWidth,height:content.bounds.height))}
        history.contentView?.layoutSubtreeIfNeeded()
    }
    func windowDidResize(_ notification: Notification) {
        if notification.object as? NSWindow === history {resizeHistoryInput()}
    }
    @objc private func goCodex() {onGoCodex()}
    func focusHistorySearch() {
        searchItem?.beginSearchInteraction()
        history.makeFirstResponder(searchField); searchField.selectText(nil)
    }
    @objc private func searchHistory() {
        matchIndex = 0; refreshList()
        refreshVisibleHistory()
        updateSearchHighlights(reveal:true)
    }
    @objc private func revealSearchResult() {if searching {matchIndex = 0; updateSearchHighlights(reveal:true)}}
    private func navigateMatch(_ direction:Int) {
        guard searching,!findMatches.isEmpty else {focusHistorySearch(); return}
        matchIndex = (matchIndex+direction+findMatches.count)%findMatches.count
        updateSearchHighlights(reveal:true)
    }
    private func updateSearchHighlights(reveal:Bool) {
        if searching {transcript.revealFileEdits(matching:searchField.stringValue)}
        guard let layout = transcript.layoutManager else {return}
        let text = transcript.string, whole = NSRange(location:0,length:(text as NSString).length)
        if !findMatches.isEmpty {layout.removeTemporaryAttribute(.backgroundColor,forCharacterRange:whole)}
        findMatches = searching ? HistorySearch.ranges(in:text,query:searchField.stringValue) : []
        matchIndex = findMatches.isEmpty ? 0 : min(matchIndex,findMatches.count-1)
        for (index,range) in findMatches.enumerated() {
            layout.addTemporaryAttribute(.backgroundColor,value:AppAccent.color.withAlphaComponent(index == matchIndex ? 0.38 : 0.18),forCharacterRange:range)
        }
        var match: HistoryDetailState.Match?
        if searching {
            let titleHit = conversations.first(where:{$0.key == selected}).map {!HistorySearch.ranges(in:$0.title,query:searchField.stringValue).isEmpty} ?? false
            let text = findMatches.isEmpty ? L10n.text(.conversation,titleHit ? "chatWindow.updateSearchHighlights.text" : "chatWindow.updateSearchHighlights.text.2") : "\(matchIndex+1) / \(findMatches.count)"
            match = .init(text:text,canNavigate:!findMatches.isEmpty)
        }
        if detailState.match != match { detailState.match = match }
        if reveal,!findMatches.isEmpty {transcript.scrollRangeToVisible(findMatches[matchIndex])}
    }
    private func refreshList(changed:Conversation? = nil) {
        guard history.isVisible && !history.isMiniaturized else {return}
        let query = searchField.stringValue
        if let changed {
            if searching {
                var matches = Set(visibleConversations.map(\.key))
                if HistorySearch.filter([changed],query:query).isEmpty {
                    matches.remove(changed.key)
                    snippets.removeValue(forKey:changed.key)
                } else {
                    matches.insert(changed.key)
                    snippets[changed.key] = HistorySearch.snippet(changed,query:query)
                }
                visibleConversations = conversations.filter {matches.contains($0.key)}
            } else {visibleConversations = conversations}
            searchDataSignature.removeAll()
        } else {
            let signature = [query] + conversations.flatMap {[$0.key,$0.title] + (searching ? $0.turns.map {$0.bodyReference.id} : [])}
            if signature != searchDataSignature {
                visibleConversations = HistorySearch.filter(conversations,query:query)
                snippets = Dictionary(uniqueKeysWithValues:visibleConversations.compactMap { conversation in
                    HistorySearch.snippet(conversation,query:query).map {(conversation.key,$0)}
                })
                searchDataSignature = signature
            }
        }
        let rows = visibleConversations.map { ConversationListRow($0, snippet: snippets[$0.key]) }
        if sidebarState.rows != rows { sidebarState.rows = rows }
        let selection = rows.first(where: { $0.id == selected })?.id
        if sidebarState.selection != selection { sidebarState.selection = selection }
        if sidebarState.query != query { sidebarState.query = query }
        let readOnly = inputStates[.history]?.readOnly == true
        if sidebarState.readOnly != readOnly { sidebarState.readOnly = readOnly }
    }
    private func renameConversation(_ key: String) {
        guard let conversation = conversations.first(where: { $0.key == key }) else { return }
        let alert = NSAlert(); alert.messageText = L10n.text(.conversation,"chatWindow.renameConversation.messageText")
        alert.informativeText = L10n.text(.conversation,"chatWindow.renameConversation.informativeText")
        let field = NSTextField(string:conversation.title)
        field.frame = NSRect(x:0,y:0,width:340,height:24); field.usesSingleLineMode = true
        alert.accessoryView = field; alert.addButton(withTitle:L10n.text(.conversation,"chatWindow.renameConversation.button")); alert.addButton(withTitle:L10n.text(.conversation,"chatWindow.renameConversation.button.2"))
        alert.applyAccent()
        alert.beginSheetModal(for:history) { [weak self] response in
            guard response == .alertFirstButtonReturn else {return}
            let title = field.stringValue.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
            if !title.isEmpty {self?.onRename(key,title)}
        }
        alert.window.makeFirstResponder(field); field.selectText(nil)
    }
    private func confirmDeleteConversation(_ key:String) {
        guard inputStates[.history]?.readOnly != true,let conversation = conversations.first(where:{$0.key == key}) else {return}
        let alert = NSAlert(); alert.alertStyle = .warning; alert.messageText = L10n.text(.conversation,"chatWindow.confirmDeleteConversation.messageText")
        alert.informativeText = L10n.format(.conversation,"chatWindow.confirmDeleteConversation.informativeText",String(describing:conversation.title))
        alert.addButton(withTitle:L10n.text(.conversation,"chatWindow.renameConversation.button.2")); alert.addButton(withTitle:L10n.text(.conversation,"chatWindow.confirmDeleteConversation.button")).hasDestructiveAction = true
        alert.beginDangerousSheet(for:history) { [weak self] response in
            if response == .alertSecondButtonReturn {self?.onDelete(key)}
        }
    }
    func discardHistory(_ key:String) {
        // 渲染缓存按轮次键保存，会话删除必须清空整页，而不是拿会话键查轮次缓存。
        invalidateHistoryDisplay()
        drafts.forget(key); models.forget(key); composerModels.forget(key)
        if selected == key {historyEditor.string = ""; renderedConversation = nil}
    }
    func clearDrafts() {drafts.clear(); models.clearSelections(); composerModels.clearSelections(); composerEditor.string = ""; historyEditor.string = ""}
    @objc private func newChat() {onNew(.history)}
    @objc private func chooseFolder() {onFolder(.history)}
    @objc private func revealFolder() {onRevealFolder()}
    func clearFailure() {composerView.clearFailure()}
    func showFailure(_ failure:AppFailure,restore:@escaping () -> Void) {composerView.showFailure(failure,busy:busy,restore:restore)}
    func submit(_ editor:MessageEditor,nextTurnAfter:String? = nil) {
        let entry:ChatEntry = editor === composerEditor ? .composer : .history
        guard let state = inputStates[entry],state.canSend(models:modelSettings(entry)),let key = state.conversation?.key else {return}
        let text = editor.string.trimmingCharacters(in:.whitespacesAndNewlines)
        if !text.isEmpty {onSubmit(key,text,entry,nextTurnAfter)}
    }
    @discardableResult func clearSubmittedDraft(key:String,fromComposer:Bool,text:String) -> Bool {
        let entry:ChatEntry = fromComposer ? .composer : .history
        drafts.clearSubmitted(key:key,entry:entry,text:text)
        guard drafts.target(entry) == key else {return false}
        let input = editor(entry)
        guard input.string.trimmingCharacters(in:.whitespacesAndNewlines) == text else {return false}
        input.string = ""
        return true
    }
    func restoreInput(_ text:String,key:String,entry:ChatEntry) {
        guard drafts.target(entry) == key else {return}
        if editor(entry).string.isEmpty {editor(entry).string = text}
    }
    func refresh(_ conversations:[Conversation],selected:Conversation,historyState:ChatInputState,composerState:ChatInputState) {
        for (entry,state) in [(ChatEntry.history,historyState),(.composer,composerState)] {
            if let restored = drafts.select(state.conversation?.key,entry:entry,current:editor(entry).string) {
                editor(entry).string = restored
                if entry == .composer {clearFailure()}
            }
            inputStates[entry] = state
        }
        conversationSource = conversations
        self.selected = selected.key; self.busy = historyState.runningTitle != nil
        let historyVisible = history.isVisible && !history.isMiniaturized
        if historyVisible {order.update(conversationSource)}
        inheritedSettings.update(settings:historyState.modelSettings,conversation:selected,notice:historyState.modelNote,hookModel:historyState.hookModel)
        refreshList()
        if detailState.title != selected.title { detailState.title = selected.title }
        let help = selected.kind.title+L10n.format(.conversation,"chatWindow.refresh.text",String(describing:selected.turns.count))+selected.title
        if detailState.titleHelp != help { detailState.titleHelp = help }
        workspaceStatus.update(conversation:selected,executing:historyState.executing,visible:historyVisible)
        if historyVisible {history.toolbar?.validateVisibleItems()}
        historyEditor.placeholder = selected.external ? L10n.text(.conversation,"chatWindow.refresh.text.2") : historyPlaceholder
        let messageFont = NSFont.systemFont(ofSize:PetPreferences.shared.number("messageFontSize"))
        historyModel.font = messageFont; inheritedSettings.font = messageFont
        historyEditor.update(font:messageFont,editable:historyState.canEdit)
        composerView.refresh(font:messageFont,state:composerState) { [weak self, kind = composerState.kind] in
            guard let self else {return []}
            var pickerOrder = ConversationOrder()
            pickerOrder.update(self.conversationSource.filter {$0.kind == kind})
            return pickerOrder.conversations
        }
        historyModel.isEnabled = historyState.canEdit && !selected.external
        let title = L10n.text(.conversation, historyState.desktopPreparing ? "chatWindow.refresh.heading" : historyState.stopping ? "chatWindow.refresh.heading.2" : "chatWindow.button.2")
        let actions = HistoryDetailState.Actions(external:selected.external,canRetry:selected.external && historyState.showsModelRetry,
            retryEnabled:!historyState.sending,stopTitle:historyState.ownsRunningTask || historyState.desktopPreparing ? title : nil,
            stopEnabled:!historyState.stopping,check:historyState.unconfirmed,nextTurnAfter:historyState.nextTurnAfter)
        if detailState.actions != actions { detailState.actions = actions }
        if detailState.status != historyState.historyNote { detailState.status = historyState.historyNote }
        let helpText = historyState.replyNote ?? historyState.historyNote
        if detailState.statusHelp != helpText { detailState.statusHelp = helpText }
        history.title = selected.title.split(whereSeparator:{$0.isWhitespace}).joined(separator:" "); history.subtitle = selected.kind.title
        if historyVisible {resizeHistoryInput()}
        updateShortcuts()
        composerView.updateLayout()
        layoutHistoryModel()
        composerEditor.placeholder = composerState.kind == .project ? L10n.text(.conversation,"chatWindow.refresh.text.2") : PetPreferences.shared.fixedText(L10n.text(.dialogue,"dialogue.composerPlaceholder"))
        let messageDirectory = selected.cwd.isEmpty ? nil : URL(fileURLWithPath:selected.cwd,isDirectory:true)
        transcript.linkBaseDirectory = {messageDirectory}
        guard historyVisible else {return}
        refreshTranscript(selected)
    }

    func refreshTurn(_ turn:Turn,in conversation:Conversation,previousMessageAt:Date?,editsChanged:Bool) {
        if composerVisible,inputStates[.composer]?.conversation === conversation {
            composerView.refreshTurn(turn,in:conversation,editsChanged:editsChanged)
        }
        guard history.isVisible,!history.isMiniaturized else {return}
        var reordered = false
        if let date = turn.lastMessageAt,date != previousMessageAt {
            reordered = order.messageChanged(in:conversation,from:previousMessageAt,to:date)
        }
        if searching || reordered {refreshList(changed:conversation)}
        guard selected == conversation.key else {return}
        if editsChanged {
            workspaceStatus.update(conversation:conversation,executing:true,visible:true)
        }
        let page = historyPage.range(count:conversation.turns.count)
        if conversation.turns[page].contains(where:{$0 === turn}) {refreshTranscript(conversation)}
    }

    private func refreshTranscript(_ selected:Conversation) {
        let selectionChanged = renderedConversation != selected.key
        if pageConversation != selected.key {historyPage = HistoryPageWindow(); pageConversation = selected.key; pageQuery = nil}
        if pageQuery != searchField.stringValue {
            pageQuery = searchField.stringValue
            if searching,let index = selected.turns.firstIndex(where:{HistorySearch.matches($0,query:searchField.stringValue)}) {historyPage.reveal(index)}
            else if !searching {historyPage = HistoryPageWindow()}
        }
        let range = historyPage.range(count:selected.turns.count)
        let turns = Array(selected.turns[range])
        onHistoryPage(selected,turns)
        let pageChanged = renderedPageStart != range.lowerBound
        let page: HistoryDetailState.Page? = selected.turns.count > HistoryPageWindow.size ? .init(
            text:L10n.format(.conversation,"chatWindow.refreshTranscript.text.3",String(range.lowerBound+1),String(range.upperBound),String(selected.turns.count)),
            hasPrevious:range.lowerBound > 0,hasNext:range.upperBound < selected.turns.count) : nil
        if detailState.page != page { detailState.page = page }
        let signature = transcriptRenderer.style(selected) + turns.flatMap {[ $0.key ] + transcriptRenderer.turnSignature($0)}
        let contentChanged = selectionChanged || pageChanged || signature != renderedTranscriptSignature
        if contentChanged {
            let readingOrigin = transcript.enclosingScrollView?.contentView.bounds.origin
            transcript.setContent(transcriptRenderer.content(selected,turns:turns),reset:selectionChanged || pageChanged)
            if (selectionChanged || pageChanged) && !searching {
                if historyPage.followsLatest {transcript.scrollToEndOfDocument(nil)} else {transcript.scrollToBeginningOfDocument(nil)}
            }
            else if let scroll = transcript.enclosingScrollView,let readingOrigin {
                scroll.contentView.scroll(to:readingOrigin); scroll.reflectScrolledClipView(scroll.contentView)
            }
            renderedTranscriptSignature = signature
        }
        if selectionChanged {matchIndex = 0}
        renderedConversation = selected.key; renderedPageStart = range.lowerBound
        if contentChanged || searching || !findMatches.isEmpty {updateSearchHighlights(reveal:searching && (selectionChanged || pageChanged))}
    }
    @objc private func accentChanged() {
        transcriptRenderer.invalidate()
        renderedTranscriptSignature = []
        refreshVisibleHistory()
    }
    @objc private func historyScrolled(_ notification:Notification) {
        guard let clip = notification.object as? NSClipView else {return}
        let scrolled = clip.bounds.minY > 0
        if detailState.scrolled != scrolled { detailState.scrolled = scrolled }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender == composer {hideComposer(); return false}
        sender.makeFirstResponder(nil)
        return true
    }
    func invalidateHistoryDisplay() {
        transcriptRenderer.invalidate(); renderedTranscriptSignature.removeAll()
        renderedConversation = nil; searchDataSignature.removeAll()
    }
    private func moveHistoryPage(_ direction:Int) {
        guard let current = conversations.first(where:{$0.key == selected}) else {return}
        historyPage.move(direction,count:current.turns.count)
        refreshVisibleHistory()
    }
    func windowWillClose(_ notification:Notification) {
        guard notification.object as? NSWindow === history else {return}
        workspaceStatus.deactivate()
        transcriptRenderer.invalidate()
        renderedTranscriptSignature.removeAll(); renderedConversation = nil
        renderedPageStart = nil; pageConversation = nil; pageQuery = nil
        searchDataSignature.removeAll(); snippets.removeAll()
        order = ConversationOrder(); visibleConversations.removeAll(); sidebarState.rows = []; sidebarState.selection = nil
        findMatches.removeAll(); matchIndex = 0
        transcript.releaseRenderedContent()
        onReleaseHistory()
    }
    func windowDidMiniaturize(_ notification:Notification) {if notification.object as? NSWindow === history {workspaceStatus.deactivate()}}
    func openHistory() {
        hideComposer(); onOpenHistory()
        if let icon = AppIcons.application {NSApp.applicationIconImage = icon}
        history.miniwindowImage = NSApp.applicationIconImage
        // 历史窗口打开或最小化期间保留 Dock 入口，关闭后移除。
        InterfaceWindows.shared.focus(history)
        refreshVisibleHistory()
        history.contentView?.layoutSubtreeIfNeeded()
        if searching {updateSearchHighlights(reveal:true)}
        else {transcript.scrollToEndOfDocument(nil)}
    }
    private func refreshVisibleHistory() {
        guard let current = inputStates[.history]?.conversation else {return}
        // 搜索、重新打开和取消最小化只刷新显示，不重置发送状态、只读保护和原会话设置。
        refresh(conversationSource,selected:current,historyState:inputStates[.history] ?? ChatInputState(),composerState:inputStates[.composer] ?? ChatInputState())
    }
    func windowDidDeminiaturize(_ notification:Notification) {
        if notification.object as? NSWindow === history {refreshVisibleHistory()}
    }
    func windowWillMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow === history {history.miniwindowImage = NSApp.applicationIconImage}
    }
}
