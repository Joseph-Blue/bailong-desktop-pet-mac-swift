import SwiftUI
import ServiceManagement
import UniformTypeIdentifiers

final class SettingsPanel: NSObject, NSWindowDelegate, NSSearchFieldDelegate, NSToolbarDelegate {
    let window = SettingsWindow(contentRect:NSRect(x:0,y:0,width:1040,height:900),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    let preferences: PetPreferences
    let catalog: Catalog?
    private lazy var templateEditor: SettingsTemplateEditor = {
        let editor = SettingsTemplateEditor()
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.allowsUndo = true
        return editor
    }()
    private lazy var appearancePage = MaterialPreview(preferences:preferences,window:window,
        onPreviewDetails:{ [weak self] in self?.onPreviewDetails() })
    private let aboutPage = AboutPageController()
    private lazy var workspacePage = WorkspaceSettingsActions(preferences:preferences,window:window,reload:{ [weak self] in self?.render() },clear:{ [weak self] completion in
        guard let action = self?.onClearDefaultWorkspace else {completion(.failure(PetFailure(message:L10n.text(.settings,"settingsWindow.settingsPanel.message")))); return}
        action(completion)
    })
    private let splitController = NSSplitViewController()
    private let navigation = SettingsNavigation()
    private let detail = NSView()
    private let pageLocation = SettingsPageLocation()
    private var pageHost: NSView?
    private let searchField = NSSearchField()
    private var searchItem:NSSearchToolbarItem?
    private let searchResults = SettingsSearchResults()
    private lazy var searchIndex = SettingsSearchEntry.all(catalog:catalog)
    private var selected: SettingsSection { navigation.section }
    private var detailPage:SettingsDetail?
    private var itemList:SettingsItemList?
    private var listPositions = [SettingsSection:SettingsItemList.Position]()
    private var renderedSection: SettingsSection?
    private var hasShown = false
    private var hasSavedFrame = false
    var onClose: () -> Void = {}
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
    init(preferences: PetPreferences = .shared, catalog: Catalog? = nil) {
        self.preferences = preferences; self.catalog = catalog
        super.init()
        NotificationCenter.default.addObserver(self,selector:#selector(startupRegistrationChanged),name:FollowLauncher.didChange,object:nil)
        window.title = L10n.text(.settings,"settingsWindow.title"); window.isReleasedWhenClosed = false; window.delegate = self
        window.styleMask.insert(.fullSizeContentView)
        window.collectionBehavior.insert(.fullScreenNone)
        window.minSize = NSSize(width:800,height:540)
        if let screen = NSScreen.main {window.setContentSize(NSSize(width:min(1040,screen.visibleFrame.width-80),height:min(900,screen.visibleFrame.height-80)))}
        window.focusSearch = { [weak self] in
            guard let self else {return}
            self.searchItem?.beginSearchInteraction(); self.window.makeFirstResponder(self.searchField)
        }
        searchResults.onOpen = { [weak self] in self?.revealSetting($0) }
        searchResults.onCancel = { [weak self] in self?.clearSearch(); self?.window.makeFirstResponder(self?.searchField) }
        searchResults.isHidden = true; searchResults.translatesAutoresizingMaskIntoConstraints = false
        detail.addSubview(searchResults)
        NSLayoutConstraint.activate([
            searchResults.topAnchor.constraint(equalTo:detail.safeAreaLayoutGuide.topAnchor),searchResults.bottomAnchor.constraint(equalTo:detail.bottomAnchor),
            searchResults.leadingAnchor.constraint(equalTo:detail.leadingAnchor),searchResults.trailingAnchor.constraint(equalTo:detail.trailingAnchor)
        ])
        let sidebarController = NSHostingController(rootView: SettingsSidebar(
            navigation: navigation,
            select: { [weak self] in self?.select($0) },
            restorePage: { [weak self] in self?.restorePage() },
            restoreAll: { [weak self] in self?.restoreAll() },
            close: { [weak window] in window?.performClose(nil) }
        ))
        let destination = NSViewController(); destination.view = detail
        let sidebarItem = NSSplitViewItem(sidebarWithViewController:sidebarController)
        sidebarItem.minimumThickness = 180; sidebarItem.maximumThickness = 260; sidebarItem.canCollapse = true
        sidebarItem.allowsFullHeightLayout = true
        let detailItem = NSSplitViewItem(viewController:destination); detailItem.minimumThickness = 560
        splitController.addSplitViewItem(sidebarItem); splitController.addSplitViewItem(detailItem)
        splitController.splitView.dividerStyle = .thin
        window.contentViewController = splitController
        let toolbar = NSToolbar(identifier:"BailongSettingsToolbar"); toolbar.delegate = self; toolbar.displayMode = .iconOnly
        window.toolbar = toolbar; window.toolbarStyle = .unified
        splitController.splitView.setPosition(200,ofDividerAt:0)
        window.center()
        hasSavedFrame = window.restoreSavedFrame(named:"BailongSettingsWindow")
    }
    func show(section: SettingsSection? = nil,groupTitle:String? = nil) {
        preferences.refreshDesktopVersion()
        if let section {
            select(section)
        } else if renderedSection != selected {
            render()
        }
        if !hasShown {
            if !hasSavedFrame {window.zoom(nil)}
            hasShown = true
        }
        InterfaceWindows.shared.focus(window)
        if let groupTitle, pageHost != nil {
            pageLocation.target = .init(title: groupTitle)

        }
    }
    func select(_ section:SettingsSection,detail:SettingsDetail? = nil) {
        let changed = renderedSection != section || detailPage != detail
        if changed,!window.makeFirstResponder(nil) {return}
        clearSearch()
        if navigation.section != section { navigation.section = section }
        detailPage = detail
        if changed {render()}
    }
    func windowWillClose(_ notification: Notification) {
        window.makeFirstResponder(nil)
        appearancePage.dismissPreview()
        releaseItemList(); detailPage = nil
        removeHostedPage()
        renderedSection = nil
        NSApp.removeWindowsItem(window)
        onClose()
    }
    func windowWillReturnFieldEditor(_ sender:NSWindow,to client:Any?) -> Any? {
        guard let field = client as? SettingsTemplateField else {return nil}
        templateEditor.allowsTokens = field.allowsTokens
        return templateEditor
    }
    func controlTextDidChange(_ notification:Notification) {
        guard notification.object as? NSTextField === searchField else {return}
        searchSettings()
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {[.init("settings-sidebar"),.init("settings-divider"),.flexibleSpace,.init("settings-search")]}
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {toolbarAllowedItemIdentifiers(toolbar)}
    func toolbar(_ toolbar: NSToolbar,itemForItemIdentifier id: NSToolbarItem.Identifier,willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        if id.rawValue == "settings-search" {
            let item = NSSearchToolbarItem(itemIdentifier:id)
            searchField.placeholderString = L10n.text(.settings,"settingsWindow.toolbar.text"); searchField.setAccessibilityLabel(L10n.text(.settings,"settingsWindow.toolbar.text.2"))
            searchField.sendsSearchStringImmediately = true; searchField.delegate = self
            searchField.target = self; searchField.action = #selector(searchSettings)
            item.searchField = searchField; item.label = L10n.text(.settings,"settingsWindow.toolbar.text"); item.preferredWidthForSearchField = 240
            searchItem = item
            return item
        }
        if id.rawValue == "settings-divider" {return NSTrackingSeparatorToolbarItem(identifier:id,splitView:splitController.splitView,dividerIndex:0)}
        guard id.rawValue == "settings-sidebar" else {return nil}
        let item = NSToolbarItem(itemIdentifier:id); item.label = L10n.text(.settings,"settingsWindow.toolbar.label")
        item.image = NSImage(systemSymbolName:"sidebar.left",accessibilityDescription:item.label)
        item.target = splitController; item.action = #selector(NSSplitViewController.toggleSidebar(_:)); item.isBordered = true; item.installHoverHelp()
        return item
    }
    @objc private func searchSettings() {
        if let editor = searchField.currentEditor() as? NSTextView,editor.hasMarkedText() {return}
        searchResults.show(SettingsSearchEntry.matching(searchField.stringValue,in:searchIndex))
        updateSearchPresentation()
    }
    private func updateSearchPresentation() {
        let searching = !searchField.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
        searchResults.isHidden = !searching
        pageHost?.isHidden = searching
        itemList?.isHidden = searching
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
        if pageHost != nil {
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
                                     play: { [weak self] in self?.previewItem($0) }, onLinePreview: onLinePreview)
            }
        case .activity: hostPage { ActivitySettingsPage(preferences: preferences, catalog: catalog, onPreview: onPreview) }
        case .messages:
            let topic:MessageSettingsPage.Topic?
            if case .messages(let current) = detailPage {
                topic = current
            } else {topic = nil}
            hostPage {
                MessageSettingsPage.Page(preferences: preferences, topic: topic, recoveryReason: historyRecoveryReason(),
                                         back: { [weak self] in self?.select(.messages) }, onPreview: onMessagePreview)
            }
        case .appearance: hostPage { AppearanceSettingsPage(preferences: preferences, preview: appearancePage) }
        case .advanced:
            hostPage {
                AdvancedSettingsView(preferences: preferences, workspace: workspacePage, recoveryReason: historyRecoveryReason(),
                    exportHistory: { [weak self] in self?.exportOriginalHistory() },
                    reloadHistory: { [weak self] in
                        do { try self?.onReloadHistory?(); self?.render() }
                        catch { showError(settingsText("settingsWindow.advanced.error"),error) }
                    }, exportSettings: { [weak self] in self?.exportSettings() }, importSettings: { [weak self] in self?.importSettings() },
                    clearData: { [weak self] in self?.clearLocalData() }, clearCache: { [weak self] in self?.clearLocalCache() })
            }
        case .updates: hostPage { UpdateSettingsView(preferences: preferences) }
        case .about: installPage(NSHostingView(rootView: AboutSettingsView(page: aboutPage)))
        case .developer: hostPage { PerformanceSettingsView(preferences: preferences) }
        }
        updateSearchPresentation()
    }
    private func hostPage<Rows: View>(@ViewBuilder _ rows: () -> Rows) {
        let content = rows()
        let host = NSHostingView(rootView: SettingsPageView(location: pageLocation) { content })
        installPage(host)
    }
    private func installPage(_ host: NSView) {
        pageHost = host
        detail.addSubview(host, positioned: .below, relativeTo: searchResults)
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: detail.safeAreaLayoutGuide.topAnchor),
            host.bottomAnchor.constraint(equalTo: detail.bottomAnchor),
            host.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: detail.trailingAnchor)
        ])
    }

    private func removeHostedPage() {
        pageHost?.removeFromSuperview()
        pageHost = nil
        pageLocation.target = nil
    }

    private func releaseItemList() {
        guard let itemList else {return}
        listPositions[itemList.section] = itemList.position
        itemList.removeFromSuperview(); self.itemList = nil
    }
    private func previewItem(_ item:SettingsListItem) {
        guard let clip = item.preview else {return}
        if case .template(let key,_) = item.kind {onLinePreview(clip,preferences.statusLine(key))}
        else {onPreview(clip)}
    }
    private func showItemList(_ items:[SettingsListItem]) {
        let host = detail
        let section = selected
        let list = SettingsItemList(items:items,section:section,window:window,preferences:preferences,
            back:{ [weak self] in self?.select(section) },
            play:{ [weak self] in self?.previewItem($0) })
        itemList = list
        host.addSubview(list,positioned:.below,relativeTo:searchResults); list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([list.topAnchor.constraint(equalTo:host.safeAreaLayoutGuide.topAnchor),list.bottomAnchor.constraint(equalTo:host.bottomAnchor),
            list.leadingAnchor.constraint(equalTo:host.leadingAnchor),list.trailingAnchor.constraint(equalTo:host.trailingAnchor)])
        host.layoutSubtreeIfNeeded()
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
            guard let action = self?.onClearLocalData else {throw PetFailure(message:L10n.text(.settings,"settingsWindow.clearLocalData.message"))}
            try action()
        }
    }
    @objc private func clearLocalCache() {
        confirmStorage(title:L10n.text(.settings,"settingsWindow.clearLocalCache.title"),body:L10n.text(.settings,"settingsWindow.clearLocalCache.text"),button:L10n.text(.settings,"settingsWindow.clearLocalCache.text.2")) {try LocalStorage.clearCache()}
    }
    private func confirmStorage(title:String,body:String,button:String,action:@escaping () throws -> Void) {
        window.makeFirstResponder(nil)
        let alert = NSAlert(); alert.alertStyle = .warning; alert.messageText = title; alert.informativeText = body
        alert.addButton(withTitle:L10n.text(.settings,"autostart.configure.button")); alert.addButton(withTitle:button).hasDestructiveAction = true
        alert.beginDangerousSheet(for:window) { [weak self] response in
            guard response == .alertSecondButtonReturn else {return}
            do {try action(); self?.render()} catch {showError(L10n.text(.settings,"settingsWindow.confirmStorage.error"),error)}
        }
    }
    @objc private func restorePage() {window.makeFirstResponder(nil); preferences.reset(selected.keys); render(); if selected == .appearance {appearancePage.showPreview()} else if selected == .identity {onMessagePreview(.preview)}}
    @objc private func restoreAll() {
        window.makeFirstResponder(nil); appearancePage.dismissPreview()
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = L10n.text(.settings,"settingsWindow.restoreAll.messageText")
        alert.informativeText = L10n.text(.settings,"settingsWindow.restoreAll.informativeText")
        alert.addButton(withTitle:L10n.text(.settings,"autostart.configure.button"))
        let confirm = alert.addButton(withTitle:L10n.text(.settings,"settingsWindow.confirm"))
        confirm.hasDestructiveAction = true
        alert.buttons[0].keyEquivalent = "\u{1b}"; confirm.keyEquivalent = ""
        alert.beginDangerousSheet(for:window) { [weak self] response in guard response == .alertSecondButtonReturn, let self else {return}; self.preferences.reset(Array(PetPreferences.defaults.keys)); self.render() }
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
        let ext = historyExportExtension()
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension:ext) ?? .data]; panel.nameFieldStringValue = L10n.text(.settings,"settingsWindow.exportOriginalHistory.text")+ext
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard response == .OK,let url = panel.url,let self else {return}
            do {try self.onExportHistory?(url)} catch {showError(L10n.text(.settings,"settingsWindow.exportOriginalHistory.error"),error)}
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
