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
final class ChatInterface: NSObject, NSWindowDelegate {
    private let preferences: PetPreferences
    private var loadedComposer: ChatComposer?
    private var pendingComposerFont: NSFont?
    private var pendingComposerStatus: String?
    var hasLoadedComposer: Bool { loadedComposer != nil }
    func isComposerWindow(_ window: NSWindow) -> Bool { loadedComposer?.composer === window }
    var composer:ComposerPanel {ensureComposer().composer}
    var composerEditor:MessageEditor {ensureComposer().composerEditor}
    func setComposerStatus(_ text:String) {
        if let loadedComposer { loadedComposer.setStatus(text) }
        else { pendingComposerStatus = text }
    }
    var composerVisible:Bool {loadedComposer?.composerVisible ?? false}
    var composerFrame:NSRect {loadedComposer?.composerMotion.frame ?? NSRect(x:0,y:0,width:ComposerDisplay.preferredWidth,height:420)}
    func moveComposer(to origin:NSPoint,screenFrame:CGRect? = nil) {ensureComposer().move(to:origin,screenFrame:screenFrame)}
    let history = HistoryWindow(contentRect:NSRect(x:0,y:0,width:1100,height:850),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
    let historyEditor = MessageEditor()
    private lazy var historyReadingContainer = NSView()
    private var historyText:MessageTextView?
    var transcript:MessageTextView {
        if let historyText {return historyText}
        let view = MessageTextView()
        view.historyFooters = HistoryTranscriptFooters()
        historyText = view
        return view
    }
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
    var onComposerResize:() -> Void = {} { didSet { loadedComposer?.onLayoutSizeChange = onComposerResize } }
    var presentingFolderPicker:Bool = false { didSet { loadedComposer?.presentingFolderPicker = presentingFolderPicker } }
    var isPetInteraction:(NSEvent) -> Bool = { _ in false } { didSet { loadedComposer?.isPetInteraction = isPetInteraction } }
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
        self.models = models; self.preferences = preferences
        super.init()
        history.collectionBehavior.insert(.fullScreenNone)
        history.title = PetPreferences.productName+L10n.text(.conversation,"chatWindow.heading")
        history.isReleasedWhenClosed = false; history.delegate = self
        history.contentMinSize = NSSize(width:760,height:600)
        history.styleMask.insert(.fullSizeContentView)
        searchField.placeholderString = L10n.text(.conversation,"chatWindow.toolbar.text")
        searchField.setAccessibilityLabel(L10n.text(.conversation,"chatWindow.toolbar.text.2"))
        searchField.sendsSearchStringImmediately = true; searchField.target = self; searchField.action = #selector(searchHistory)
        history.toolbarStyle = .unified
        history.focusSearch = { [weak self] in self?.focusHistorySearch() }
        history.nextMatch = { [weak self] backwards in self?.navigateMatch(backwards ? -1 : 1) }
        historyEditor.placeholder = historyPlaceholder
        historyEditor.usesCompactContextMenu = true
        history.acceptsMouseMovedEvents = true
        historyModel = ModelSelector(models)
        historyModel.onSummaryChange = { [weak self] in self?.updateHistoryModelWidth() }
        workspaceStatus.onOpen = { [weak self] in self?.onOpenWorkspace($0) }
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
    private func mountHistoryContent() {
        if historyText?.enclosingScrollView == nil {
            transcript.isEditable = false; transcript.isSelectable = true
            transcript.selectionBackground = .windowBackgroundColor
            transcript.onContentLayoutChange = { [weak self] in self?.updateSearchHighlights(reveal:false) }
            let reading = ChatViewLayout.editorScroll(transcript); reading.drawsBackground = false
            // 保留 TextKit 行内留白，使实际文字起点与顶部信息行同为 24pt。
            transcript.textContainerInset = NSSize(width:24-(transcript.textContainer?.lineFragmentPadding ?? 0),height:14)
            reading.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self,selector:#selector(historyScrolled(_:)),name:NSView.boundsDidChangeNotification,object:reading.contentView)
            reading.frame = historyReadingContainer.bounds
            reading.autoresizingMask = [.width,.height]
            historyReadingContainer.addSubview(reading)
        }
        guard history.contentViewController == nil else {return}
        historyInput = ChatViewLayout.inputBox(historyEditor)
        let sidebar = HistorySidebar(
            state: sidebarState,
            select: { [weak self] in self?.onSelect($0) },
            revealMatch: { [weak self] in self?.revealSearchResult() },
            rename: { [weak self] in self?.renameConversation($0) },
            sync: { [weak self] in self?.onSyncTitle($0) },
            delete: { [weak self] in self?.confirmDeleteConversation($0) }
        )
        let detail = HistoryDetailView(state:detailState, transcript:historyReadingContainer, editor:historyInput,
            workspace:workspaceStatus, model:historyModel, inherited:inheritedSettings,
            match:{ [weak self] in self?.navigateMatch($0) }, page:{ [weak self] in self?.moveHistoryPage($0) },
            retry:{ [weak self] in self?.onRetrySettings(.history) }, stop:{ [weak self] in self?.stopTarget(.history) },
            check:{ [weak self] in self?.checkTarget(.history) }, send:{ [weak self] nextTurnAfter in
                guard let self else {return}
                self.submit(self.historyEditor,nextTurnAfter:nextTurnAfter)
            })
        history.contentViewController = NSHostingController(rootView:HistoryWindowContent(sidebar:sidebar,detail:detail,state:sidebarState,
            search:searchField,newChat:{ [weak self] in self?.newChat() },chooseFolder:{ [weak self] in self?.chooseFolder() },
            openCodex:{ [weak self] in self?.goCodex() },reveal:{ [weak self] in self?.revealFolder() },
            delete:{ [weak self] in self?.deleteSelectedConversation() }))
    }
    private func composerChoices(for kind: ConversationKind) -> () -> [Conversation] {
        { [weak self] in
            guard let self else {return []}
            var pickerOrder = ConversationOrder()
            pickerOrder.update(self.conversationSource.filter {$0.kind == kind})
            return pickerOrder.conversations
        }
    }
    private func ensureComposer() -> ChatComposer {
        if let loadedComposer { return loadedComposer }
        let view = ChatComposer(models:composerModels,preferences:preferences)
        view.composer.title = ""
        view.composer.isReleasedWhenClosed = false
        view.composer.delegate = self
        view.onLayoutSizeChange = onComposerResize
        view.presentingFolderPicker = presentingFolderPicker
        view.isPetInteraction = isPetInteraction
        view.onSubmit = { [weak self] nextTurnAfter in
            guard let self else {return}
            self.submit(view.composerEditor,nextTurnAfter:nextTurnAfter)
        }
        view.onOpenWorkspace = { [weak self] url in self?.onOpenWorkspace(url) }
        view.onFolder = { [weak self] in self?.onFolder(.composer) }
        view.onNew = { [weak self] in self?.onNew(.composer) }
        view.onNewDefault = { [weak self] in self?.onNewDefault(.composer) }
        view.onMode = { [weak self] mode in self?.onMode(mode) }
        view.onSelect = { [weak self] key in self?.onComposerSelect(key) }
        view.onStop = { [weak self] in self?.stopTarget(.composer) }
        view.onCheck = { [weak self] in self?.checkTarget(.composer) }
        view.onHistory = { [weak self] in self?.onComposerHistory() }
        view.onOpenCodex = { [weak self] in CodexConnection.openConversation(self?.inputStates[.composer]?.conversation?.threadID) }
        view.onRetrySettings = { [weak self] in self?.onRetrySettings(.composer) }
        view.onHide = { [weak self] in self?.onHide() }
        loadedComposer = view
        if let composerState = inputStates[.composer] {
            let font = pendingComposerFont ?? NSFont.systemFont(ofSize:preferences.number("messageFontSize"))
            view.refresh(font:font,state:composerState,choices:composerChoices(for:composerState.kind))
        }
        if let pendingComposerStatus {
            view.setStatus(pendingComposerStatus)
            self.pendingComposerStatus = nil
        }
        return view
    }
    @objc private func updateShortcuts() {
        let shortcut = preferences.sendShortcut
        for entry in [ChatEntry.composer,.history] {
            let state = inputStates[entry] ?? ChatInputState()
            let hint = shortcut.hint
            let enabled = state.canSend(models:modelSettings(entry))
            if entry == .composer {
                if let loadedComposer, loadedComposer.composerVisible {
                    loadedComposer.setSend(enabled:enabled,help:hint)
                    loadedComposer.composerEditor.setAccessibilityHelp(hint)
                }
            } else {
                if detailState.shortcut != hint { detailState.shortcut = hint }
                if detailState.canSend != enabled { detailState.canSend = enabled }
                historyEditor.setAccessibilityHelp(hint)
            }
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

    func prepareComposer() {ensureComposer().prepareLayout()}
    func showComposer() {ensureComposer().showComposer()}
    func hideComposer() {loadedComposer?.hideComposer()}
    @objc private func deleteSelectedConversation() {
        guard let selected,inputStates[.history]?.readOnly != true else {return}
        confirmDeleteConversation(selected)
    }
    private func resizeHistoryInput() {
        guard let historyInput else {return}
        let height = min(160,max(76,historyInput.contentHeight.rounded(.up)))
        if detailState.inputHeight != height { detailState.inputHeight = height }
    }
    private func updateHistoryModelWidth() {
        guard history.isVisible && !history.isMiniaturized && history.contentViewController != nil else {return}
        let model: ModelSummary = detailState.actions.external ? inheritedSettings : historyModel
        let width = model.layoutWidth
        if width != detailState.modelWidth { detailState.modelWidth = width }
    }
    func windowDidResize(_ notification: Notification) {
        if notification.object as? NSWindow === history {resizeHistoryInput()}
    }
    @objc private func goCodex() {onGoCodex()}
    func focusHistorySearch() {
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
        if !findMatches.isEmpty, whole.length > 0 {layout.removeTemporaryAttribute(.underlineStyle,forCharacterRange:whole)}
        findMatches = searching ? HistorySearch.ranges(in:text,query:searchField.stringValue) : []
        matchIndex = findMatches.isEmpty ? 0 : min(matchIndex,findMatches.count-1)
        for (index,range) in findMatches.enumerated() {
            let style: NSUnderlineStyle = index == matchIndex ? .thick : [.single, .patternDot]
            layout.addTemporaryAttribute(.underlineStyle,value:style.rawValue,forCharacterRange:range)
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
        let dialog = PetDialog(L10n.text(.conversation,"chatWindow.renameConversation.messageText"),
            message: L10n.text(.conversation,"chatWindow.renameConversation.informativeText"),
            buttons: [L10n.text(.conversation,"chatWindow.renameConversation.button"), L10n.text(.conversation,"chatWindow.renameConversation.button.2")],
            cancel: 1, entry: .text, value: conversation.title)
        dialog.present(on: history) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            let title = dialog.value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !title.isEmpty { self?.onRename(key, title) }
        }
    }
    private func confirmDeleteConversation(_ key:String) {
        guard inputStates[.history]?.readOnly != true,let conversation = conversations.first(where:{$0.key == key}) else {return}
        PetDialog(L10n.text(.conversation,"chatWindow.confirmDeleteConversation.messageText"),
            message: L10n.format(.conversation,"chatWindow.confirmDeleteConversation.informativeText",conversation.title),
            buttons: [L10n.text(.conversation,"chatWindow.renameConversation.button.2"),L10n.text(.conversation,"chatWindow.confirmDeleteConversation.button")],
            primary: nil, cancel: 0, destructive: 1).present(on: history) { [weak self] response in
                if response == .alertSecondButtonReturn {self?.onDelete(key)}
            }
    }
    func discardHistory(_ key:String) {
        // 渲染缓存按轮次键保存，会话删除必须清空整页，而不是拿会话键查轮次缓存。
        invalidateHistoryDisplay()
        drafts.forget(key); models.forget(key); composerModels.forget(key)
        if selected == key {historyEditor.string = ""; renderedConversation = nil}
    }
    func clearDrafts() {drafts.clear(); models.clearSelections(); composerModels.clearSelections(); loadedComposer?.composerEditor.string = ""; historyEditor.string = ""}
    @objc private func newChat() {onNew(.history)}
    @objc private func chooseFolder() {onFolder(.history)}
    @objc private func revealFolder() {onRevealFolder()}
    func clearFailure() {loadedComposer?.clearFailure()}
    func showFailure(_ failure:AppFailure,restore:@escaping () -> Void) {ensureComposer().showFailure(failure,busy:busy,restore:restore)}
    func submit(_ editor:MessageEditor,nextTurnAfter:String? = nil) {
        let entry:ChatEntry = editor === loadedComposer?.composerEditor ? .composer : .history
        guard let state = inputStates[entry],state.canSend(models:modelSettings(entry)),let key = state.conversation?.key else {return}
        let text = editor.string.trimmingCharacters(in:.whitespacesAndNewlines)
        if !text.isEmpty {onSubmit(key,text,entry,nextTurnAfter)}
    }
    @discardableResult func clearSubmittedDraft(key:String,fromComposer:Bool,text:String) -> Bool {
        let entry:ChatEntry = fromComposer ? .composer : .history
        drafts.clearSubmitted(key:key,entry:entry,text:text)
        guard drafts.target(entry) == key else {return false}
        guard let input = fromComposer ? loadedComposer?.composerEditor : historyEditor else {return false}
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
            let current = entry == .composer ? (loadedComposer?.composerEditor.string ?? "") : historyEditor.string
            if let restored = drafts.select(state.conversation?.key,entry:entry,current:current) {
                if entry == .composer {
                    if !restored.isEmpty || loadedComposer != nil {
                        ensureComposer().composerEditor.string = restored
                    }
                    clearFailure()
                } else {
                    historyEditor.string = restored
                }
            }
            inputStates[entry] = state
        }
        conversationSource = conversations
        self.selected = selected.key; self.busy = historyState.runningTitle != nil
        let messageFont = NSFont.systemFont(ofSize:preferences.number("messageFontSize"))
        pendingComposerFont = messageFont
        pendingComposerStatus = nil
        loadedComposer?.refresh(font:messageFont,state:composerState,choices:composerChoices(for:composerState.kind))
        updateShortcuts()
        loadedComposer?.updateLayout()

        let historyVisible = history.isVisible && !history.isMiniaturized && history.contentViewController != nil
        guard historyVisible else {
            workspaceStatus.update(conversation:selected,executing:historyState.executing,visible:false)
            return
        }
        order.update(conversationSource)
        inheritedSettings.update(settings:historyState.modelSettings,conversation:selected,notice:historyState.modelNote,hookModel:historyState.hookModel)
        refreshList()
        if detailState.title != selected.title { detailState.title = selected.title }
        let help = selected.kind.title+L10n.format(.conversation,"chatWindow.refresh.text",String(describing:selected.turns.count))+selected.title
        if detailState.titleHelp != help { detailState.titleHelp = help }
        workspaceStatus.update(conversation:selected,executing:historyState.executing,visible:true)
        let canDelete = conversations.contains { $0.key == self.selected }
        if sidebarState.canDelete != canDelete { sidebarState.canDelete = canDelete }
        historyEditor.placeholder = selected.external ? L10n.text(.conversation,"chatWindow.refresh.text.2") : historyPlaceholder
        historyModel.font = messageFont; inheritedSettings.font = messageFont
        historyEditor.update(font:messageFont,editable:historyState.canEdit)
        historyModel.isEnabled = historyState.canEdit && !selected.external
        let title = L10n.text(.conversation, historyState.desktopPreparing ? "chatWindow.refresh.heading" : historyState.stopping ? "chatWindow.refresh.heading.2" : "chatWindow.button.2")
        let actions = HistoryDetailState.Actions(external:selected.external,canRetry:selected.external && historyState.showsModelRetry,
            retryEnabled:!historyState.sending,stopTitle:historyState.ownsRunningTask || historyState.desktopPreparing ? title : nil,
            stopEnabled:!historyState.stopping,check:historyState.unconfirmed,nextTurnAfter:historyState.nextTurnAfter)
        if detailState.actions != actions { detailState.actions = actions }
        if detailState.status != historyState.historyNote { detailState.status = historyState.historyNote }
        let helpText = historyState.replyNote ?? historyState.historyNote
        if detailState.statusHelp != helpText { detailState.statusHelp = helpText }
        history.subtitle = selected.kind.title
        resizeHistoryInput()
        updateHistoryModelWidth()
        let messageDirectory = selected.cwd.isEmpty ? nil : URL(fileURLWithPath:selected.cwd,isDirectory:true)
        transcript.linkBaseDirectory = {messageDirectory}
        refreshTranscript(selected)
    }

    func refreshTurn(_ turn:Turn,in conversation:Conversation,previousMessageAt:Date?,editsChanged:Bool) {
        if composerVisible,inputStates[.composer]?.conversation === conversation {
            loadedComposer?.refreshTurn(turn,in:conversation,editsChanged:editsChanged)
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
        historyText?.needsLayout = true
        let scrolled = clip.bounds.minY > 0
        if detailState.scrolled != scrolled { detailState.scrolled = scrolled }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let loadedComposer, sender == loadedComposer.composer {hideComposer(); return false}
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
        if let reading = historyText?.enclosingScrollView {
            NotificationCenter.default.removeObserver(self,name:NSView.boundsDidChangeNotification,object:reading.contentView)
            historyText?.releaseRenderedContent()
            reading.documentView = nil
            reading.removeFromSuperview()
        }
        historyText = nil
        onReleaseHistory()
    }
    func windowDidMiniaturize(_ notification:Notification) {if notification.object as? NSWindow === history {workspaceStatus.deactivate()}}
    func openHistory() {
        hideComposer(); mountHistoryContent(); onOpenHistory()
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
