import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

final class SettingsActions: ObservableObject {
    @Published var clearingWorkspace = false
    var onPreview: (Clip) -> Void = { _ in }
    var onLinePreview: (Clip,String) -> Void = { _,_ in }
    var onMessagePreview: (MessagePurpose) -> Void = { _ in }
    var onPreviewDetails: () -> Void = {}
    var onClearLocalData: (() throws -> Void)?
    var onClearDefaultWorkspace: ((@escaping (Result<Void,Error>) -> Void) -> Void)?
    var historyRecoveryReason:() -> String? = {nil}
    var onReloadHistory:(() throws -> Void)?
    var onExportHistory:((URL) throws -> Void)?
    var historyExportExtension:() -> String = {"json"}
}

final class SettingsPanel: NSObject, NSWindowDelegate, NSSearchFieldDelegate {
    struct Position {
        var section = SettingsSection.general
        var aboutTab = AboutPageController.Tab.about
        var lists = [SettingsSection:SettingsItemList.Position]()
        var search = ""
        var standardFrame: NSRect?
    }
    private let actions: SettingsActions
    let window = SettingsWindow(contentRect:NSRect(x:0,y:0,width:1040,height:900),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    let preferences: PetPreferences
    let catalog: Catalog?
    private lazy var appearancePage = MaterialPreview(preferences:preferences,window:window,
        onPreviewDetails:{ [weak self] in self?.actions.onPreviewDetails() })
    private let aboutPage = AboutPageController()
    private lazy var workspacePage = WorkspaceSettingsActions(preferences:preferences, window:window, actions:actions)
    private let navigation = SettingsNavigation()
    private let pageLocation = SettingsPageLocation()
    private let searchField = NSSearchField()
    private let searchResults = SettingsResultsModel()
    private lazy var searchIndex = SettingsSearchEntry.all(catalog:catalog)
    private var selected: SettingsSection { navigation.section }
    private var detailPage:SettingsDetail?
    private var itemList:SettingsItemList?
    private var listPositions = [SettingsSection:SettingsItemList.Position]()
    private var renderedSection: SettingsSection?
    private var hasShown = false
    private var hasSavedFrame = false
    var onClose: (Position) -> Void = { _ in }
    init(preferences: PetPreferences = .shared, catalog: Catalog? = nil, actions: SettingsActions = SettingsActions(), position: Position = Position()) {
        self.preferences = preferences; self.catalog = catalog; self.actions = actions
        super.init()
        navigation.section = position.section
        aboutPage.selectTab(position.aboutTab)
        listPositions = position.lists
        searchField.stringValue = position.search
        NotificationCenter.default.addObserver(self,selector:#selector(startupRegistrationChanged),name:FollowLauncher.didChange,object:nil)
        window.title = L10n.text(.settings,"settingsWindow.title"); window.isReleasedWhenClosed = false; window.delegate = self
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior.insert(.fullScreenNone)
        window.minSize = NSSize(width:800,height:540)
        if let screen = NSScreen.main {window.setContentSize(NSSize(width:min(1040,screen.visibleFrame.width-80),height:min(900,screen.visibleFrame.height-80)))}
        window.focusSearch = { [weak self] in
            guard let self else {return}
            self.window.makeFirstResponder(self.searchField); self.searchField.selectText(nil)
        }
        searchResults.onOpen = { [weak self] in self?.revealSetting($0) }
        searchResults.onCancel = { [weak self] in self?.clearSearch(); self?.window.makeFirstResponder(self?.searchField) }
        searchField.placeholderString = settingsText("settingsWindow.toolbar.text")
        searchField.setAccessibilityLabel(settingsText("settingsWindow.toolbar.text.2"))
        searchField.sendsSearchStringImmediately = true; searchField.delegate = self
        searchField.target = self; searchField.action = #selector(searchSettings)
        let sidebar = SettingsSidebar(navigation:navigation,select:{ [weak self] in self?.select($0) },
            restorePage:{ [weak self] in self?.restorePage() },restoreAll:{ [weak self] in self?.restoreAll() },
            close:{ [weak window] in window?.performClose(nil) })
        window.contentViewController = NSHostingController(rootView:SettingsWindowContent(
            navigation:navigation,sidebar:sidebar,results:searchResults,searchField:searchField))
        window.toolbarStyle = .unified
        window.center()
        hasSavedFrame = window.restoreSavedFrame(named:"BailongSettingsWindow")
        if let standardFrame = position.standardFrame {window.restoredFrame = standardFrame}
    }
    func show(section: SettingsSection? = nil,groupTitle:String? = nil) {
        preferences.refreshDesktopVersion()
        if let section {
            select(section)
        } else if renderedSection != selected {
            render()
            if !searchField.stringValue.isEmpty {searchSettings()}
        }
        if !hasShown {
            if !hasSavedFrame {window.zoom(nil)}
            hasShown = true
        }
        InterfaceWindows.shared.focus(window)
        if let groupTitle, navigation.page != nil {
            pageLocation.target = .init(title: groupTitle)
        }
    }
    func select(_ section:SettingsSection,detail:SettingsDetail? = nil) {
        let changed = renderedSection != section || detailPage != detail
        if changed, let editor = window.firstResponder as? NSTextView, editor.isEditable,
           !window.makeFirstResponder(nil) { return }
        clearSearch()
        if navigation.section != section { navigation.section = section }
        detailPage = detail
        if changed {render()}
    }
    func windowWillClose(_ notification: Notification) {
        window.makeFirstResponder(nil)
        appearancePage.close()
        releaseItemList()
        let position = Position(section:selected, aboutTab:aboutPage.tab, lists:listPositions,
                                search:searchField.stringValue, standardFrame:window.restoredFrame)
        window.saveFrame(usingName:"BailongSettingsWindow")
        window.setFrameAutosaveName("")
        window.contentViewController = nil
        window.toolbar = nil
        window.delegate = nil
        window.focusSearch = {}
        searchField.delegate = nil
        searchField.target = nil
        searchResults.onOpen = { _ in }
        searchResults.onCancel = {}
        NotificationCenter.default.removeObserver(self)
        removeHostedPage()
        onClose(position)
    }
    deinit { NotificationCenter.default.removeObserver(self) }
    func controlTextDidChange(_ notification:Notification) {
        guard notification.object as? NSTextField === searchField else {return}
        searchSettings()
    }
    @objc private func searchSettings() {
        if let editor = searchField.currentEditor() as? NSTextView,editor.hasMarkedText() {return}
        searchResults.show(SettingsSearchEntry.matching(searchField.stringValue,in:searchIndex))
        updateSearchPresentation()
    }
    private func updateSearchPresentation() {
        let searching = !searchField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        navigation.searching = searching
        navigation.canResetPage = !searching && !selected.keys.isEmpty
        window.title = searching ? L10n.text(.settings,"settingsWindow.toolbar.text") : detailPage?.title ?? selected.title
    }
    private func clearSearch() {
        searchField.stringValue = ""; searchResults.show([]); updateSearchPresentation()
    }
    func control(_ control:NSControl,textView:NSTextView,doCommandBy selector:Selector) -> Bool {
        guard control === searchField,!textView.hasMarkedText(),!searchField.stringValue.isEmpty else {return false}
        switch selector {
        case #selector(NSResponder.moveDown(_:)): searchResults.focus(); return true
        case #selector(NSResponder.insertNewline(_:)): searchResults.openSelection(); return true
        case #selector(NSResponder.cancelOperation(_:)): clearSearch(); return true
        default: return false
        }
    }
    private func revealSetting(_ entry:SettingsSearchEntry) {
        let entry = entry.section == .messages ? MessageSettingsPage.prerequisite(for:entry,preferences:preferences) ?? entry : entry
        window.makeFirstResponder(nil); select(entry.section,detail:entry.detail)
        if entry.itemID == nil,entry.title == entry.detail?.title {return}
        if let tab = entry.aboutTab { aboutPage.selectTab(tab); return }
        if navigation.page != nil, itemList == nil {
            let title: String
            switch selected {
            case .developer: title = PerformanceSettingsView.searchTarget(entry, preferences: preferences)
            case .appearance: title = AppearanceSettingsPage.searchTarget(entry, preferences: preferences)
            case .activity: title = ActivitySettingsPage.searchTarget(entry, preferences: preferences)
            default: title = entry.anchorTitle ?? entry.title
            }
            pageLocation.target = .init(title: selected == .messages ? entry.anchor : title)
            return
        }
        if let itemList {
            if let id = entry.itemID {itemList.reveal(group:entry.group,id:id)}
            else if entry.detail == .lines && entry.title == IdentitySettingsPage.editWorkingLineTitle {
                let line = IdentitySettingsPage.workingLineEditTarget(preferences)
                itemList.reveal(group:line.group,id:line.key)
            }
            return
        }
    }
    @objc private func startupRegistrationChanged() {
        if selected == .general && window.isVisible {render()}
    }
    private func render() {
        guard window.contentView != nil else {return}
        removeHostedPage()
        releaseItemList()
        renderedSection = selected
        appearancePage.dismissPreview()
        window.title = selected.title
        navigation.canResetPage = !selected.keys.isEmpty
        switch selected {
        case .general:
            hostPage {
                GeneralSettingsView(preferences: preferences, window: window, configureLogin: { [weak self] in self?.configureLogin() },
                                    configureFollow: { [weak self] in FollowLauncher.configure(); self?.render() },
                                    exportCompatibility: { [weak self] in self?.exportCompatibilitySettings() })
            }
        case .identity where detailPage == .lines:showItemList(IdentitySettingsPage.items(catalog:catalog))
        case .activity where detailPage == .actions:showItemList(ActivitySettingsPage.items(catalog:catalog))
        case .identity:
            hostPage {
                IdentitySettingsView(preferences: preferences, catalog: catalog, window: window, items: IdentitySettingsPage.items(catalog: catalog),
                                     play: { [weak self] in self?.previewItem($0) }, onLinePreview: actions.onLinePreview)
            }
        case .activity: hostPage { ActivitySettingsPage(preferences: preferences, catalog: catalog, onPreview: actions.onPreview) }
        case .messages:
            let topic:MessageSettingsPage.Topic?
            if case .messages(let current) = detailPage {
                topic = current
            } else {topic = nil}
            hostPage {
                MessageSettingsPage.Page(preferences: preferences, topic: topic, recoveryReason: actions.historyRecoveryReason(),
                                         back: { [weak self] in self?.select(.messages) }, onPreview: actions.onMessagePreview)
            }
        case .appearance: hostPage { AppearanceSettingsPage(preferences: preferences, preview: appearancePage) }
        case .advanced:
            hostPage {
                AdvancedSettingsView(preferences: preferences, workspace: workspacePage, actions: actions, recoveryReason: actions.historyRecoveryReason(),
                    exportHistory: { [weak self] in self?.exportOriginalHistory() },
                    reloadHistory: { [weak self] in
                        do { try self?.actions.onReloadHistory?(); self?.render() }
                        catch { showError(settingsText("settingsWindow.advanced.error"),error) }
                    }, exportSettings: { [weak self] in self?.exportSettings() }, importSettings: { [weak self] in self?.importSettings() },
                    clearData: { [weak self] in self?.clearLocalData() }, clearCache: { [weak self] in self?.clearLocalCache() })
            }
        case .updates: hostPage { UpdateSettingsView(preferences: preferences) }
        case .about: navigation.page = AnyView(AboutSettingsView(page: aboutPage))
        case .developer: hostPage { PerformanceSettingsView(preferences: preferences) }
        }
        updateSearchPresentation()
    }
    private func hostPage<Rows: View>(@ViewBuilder _ rows: () -> Rows) {
        let content = rows()
        navigation.page = AnyView(SettingsPageView(location: pageLocation) { content })
    }
    private func removeHostedPage() {
        navigation.page = nil
        pageLocation.target = nil
    }

    private func releaseItemList() {
        guard let itemList else {return}
        listPositions[itemList.section] = itemList.position
        self.itemList = nil
    }
    private func previewItem(_ item:SettingsListItem) {
        guard let clip = item.preview else {return}
        if case .template(let key,_) = item.kind {actions.onLinePreview(clip,preferences.statusLine(key))}
        else {actions.onPreview(clip)}
    }
    private func showItemList(_ items:[SettingsListItem]) {
        let section = selected
        let list = SettingsItemList(items:items,section:section,window:window,preferences:preferences,
            back:{ [weak self] in self?.select(section) },
            play:{ [weak self] in self?.previewItem($0) })
        itemList = list
        navigation.page = list.page
        list.restore(listPositions[section])
    }
    private func configureLogin() {
        guard Bundle.main.bundleURL.pathExtension == "app" else {showError(L10n.text(.settings,"settingsWindow.configureLogin.error"),PetFailure(message:L10n.text(.settings,"settingsWindow.configureLogin.message"))); return}
        do {
            switch SMAppService.mainApp.status {
            case .enabled: try LoginLauncher.setEnabled(false)
            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
            default: try LoginLauncher.setEnabled(true)
            }
            render()
        } catch {showError(L10n.text(.settings,"settingsWindow.configureLogin.error.2"),error)}
    }
    @objc private func clearLocalData() {
        confirmStorage(title:L10n.text(.settings,"settingsWindow.clearLocalData.title"),body:L10n.text(.settings,"settingsWindow.clearLocalData.text"),button:L10n.text(.settings,"search.add.text.82")) { [weak self] in
            guard let action = self?.actions.onClearLocalData else {throw PetFailure(message:L10n.text(.settings,"settingsWindow.clearLocalData.message"))}
            try action()
        }
    }
    @objc private func clearLocalCache() {
        confirmStorage(title:L10n.text(.settings,"settingsWindow.clearLocalCache.title"),body:L10n.text(.settings,"settingsWindow.clearLocalCache.text"),button:L10n.text(.settings,"settingsWindow.clearLocalCache.text.2")) {try LocalStorage.clearCache()}
    }
    private func confirmStorage(title:String,body:String,button:String,action:@escaping () throws -> Void) {
        window.makeFirstResponder(nil)
        PetDialog(title, message:body, buttons:[L10n.text(.settings,"autostart.configure.button"),button],
                  primary:nil,cancel:0,destructive:1).present(on:window) { [weak self] response in
            guard response == .alertSecondButtonReturn else {return}
            do {try action(); self?.render()} catch {showError(L10n.text(.settings,"settingsWindow.confirmStorage.error"),error)}
        }
    }
    @objc private func restorePage() {window.makeFirstResponder(nil); preferences.reset(selected.keys); render(); if selected == .appearance {appearancePage.showPreview()} else if selected == .identity {actions.onMessagePreview(.preview)}}
    @objc private func restoreAll() {
        window.makeFirstResponder(nil); appearancePage.dismissPreview()
        PetDialog(L10n.text(.settings,"settingsWindow.restoreAll.messageText"),message:L10n.text(.settings,"settingsWindow.restoreAll.informativeText"),
            buttons:[L10n.text(.settings,"autostart.configure.button"),L10n.text(.settings,"settingsWindow.confirm")],
            primary:nil,cancel:0,destructive:1).present(on:window) { [weak self] response in guard response == .alertSecondButtonReturn, let self else {return}; self.preferences.reset(Array(PetPreferences.defaults.keys)); self.render() }
    }
    private func exportCompatibilitySettings() {
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = "白龙桌宠Swift-配置兼容备份.json"
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard response == .OK,let url = panel.url,let self else {return}
            do {
                var values = [String:Any]()
                let source = SettingsStorage.compatibilityNotice == nil ? self.preferences.defaults : UserDefaults(suiteName:SettingsStorage.domain)!
                for key in Array(PetPreferences.defaults.keys) {if let value = source.object(forKey:key) {values[key] = value}}
                let original = self.preferences.defaults.dictionary(forKey:"compatibilityRecoveredValues") ?? [:]
                values.merge(original) {_,old in old}
                try JSONSerialization.data(withJSONObject:["settings":values,"schemaVersion":source.integer(forKey:SettingsStorage.schemaKey)],options:[.prettyPrinted,.sortedKeys]).write(to:url,options:.atomic)
            } catch {showError(L10n.text(.settings,"settingsWindow.exportCompatibilitySettings.error"),error)}
        }
    }
    private func exportOriginalHistory() {
        let ext = actions.historyExportExtension()
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]; panel.nameFieldStringValue = L10n.text(.settings,"settingsWindow.exportOriginalHistory.text")+ext
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard response == .OK,let url = panel.url,let self else {return}
            do {try self.actions.onExportHistory?(url)} catch {showError(L10n.text(.settings,"settingsWindow.exportOriginalHistory.error"),error)}
        }
    }
    private func exportSettings() {
        window.makeFirstResponder(nil)
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]; panel.nameFieldStringValue = PetPreferences.productName+"设置.json"
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in guard response == .OK, let url = panel.url, let self else {return}; do {try self.preferences.exportData().write(to:url,options:.atomic)} catch {showError(L10n.text(.settings,"settingsWindow.exportSettings.error"),error)} }
    }
    private func importSettings() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else {return}
            do {try self.preferences.importData(Data(contentsOf:url),clipIDs:Set(self.catalog?.all.map(\.id) ?? [])); self.render()}
            catch {showError(L10n.text(.settings,"settingsWindow.importSettings.error"),error)}
        }
    }
}
