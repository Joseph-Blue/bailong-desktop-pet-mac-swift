import SwiftUI
import ServiceManagement

struct GeneralSettingsView: View {
    @ObservedObject var preferences: PetPreferences
    let window: NSWindow
    let configureLogin: () -> Void
    let configureFollow: () -> Void
    let exportCompatibility: () -> Void
    @ViewState private var screens = NSScreen.screens

    var body: some View {
        if let notice = preferences.compatibilityNotice ?? SettingsStorage.compatibilityNotice {
            Section {
                SettingsField(title: settingsText("settingsWindow.general.text.2"), detail: notice) {
                    Button(settingsText("settingsWindow.general.button"), action: exportCompatibility)
                }
            } header: { header("settingsWindow.general.text", "gearshape.2") }
        }
        Section {
            let login = SMAppService.mainApp.status
            SettingsField(title: settingsText("search.add.text.2"), detail: LoginLauncher.statusText) {
                Button(settingsText(login == .enabled ? "settingsWindow.general.button.2" : login == .requiresApproval
                                    ? "settingsWindow.general.button.3" : "settingsWindow.general.button.4"), action: configureLogin)
            }
            SettingsField(title: settingsText("autostart.configure.messageText"), detail: FollowLauncher.statusText) {
                Button(settingsText("settingsWindow.general.button.5"), action: configureFollow)
            }
            toggle("search.add.text.4", "rememberPosition")
        } header: { header("search.add.text", "power") }
        Section {
            SettingsField(title: settingsText("search.add.text.7"), detail: settingsText("settingsWindow.general.text.8")) {
                FinderPermissionView(window: window)
            }
            SettingsField(title: settingsText("search.add.text.9"), detail: settingsText("settingsWindow.general.text.10")) {
                Button(settingsText("settingsWindow.general.button.6")) { SystemPermissionSettings.open("Privacy_FilesAndFolders") }
            }
            SettingsField(title: settingsText("search.add.text.11"), detail: settingsText("settingsWindow.general.text.12")) {
                Button(settingsText("settingsWindow.general.button.3")) { SMAppService.openSystemSettingsLoginItems() }
            }
        } header: { header("search.add.text.6", "lock.shield") }
        Section {
            toggle("search.add.text.14", "autoFullscreen")
            SettingsField(title: settingsText("search.add.text.16"), detail: settingsText("settingsWindow.general.text.15")) {
                Picker(settingsText("search.add.text.16"), selection: preferences.choiceBinding("preferredDisplay")) {
                    Text(settingsText("settingsWindow.displays")).tag("")
                    ForEach(screens.map { (PetPreferences.displayID($0), $0.localizedName) }, id: \.0) { display in
                        Text(display.1).tag(display.0)
                    }
                    let saved = preferences.string("preferredDisplay")
                    if !saved.isEmpty && !screens.contains(where: { PetPreferences.displayID($0) == saved }) {
                        Text(settingsText("settingsWindow.refreshDisplays.text")).tag(saved)
                    }
                }.labelsHidden().frame(maxWidth: 190)
            }
        } header: { header("search.add.text.13", "display") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
        Section {
            SettingsField(title: BrowserSearchEngine.settingTitle, detail: settingsText("settingsWindow.general.text.16")) {
                Picker(BrowserSearchEngine.settingTitle, selection: preferences.choiceBinding(BrowserSearchEngine.key)) {
                    ForEach(BrowserSearchEngine.options, id: \.0) { item in Text(item.1).tag(item.0) }
                }.labelsHidden().frame(maxWidth: 190)
            }
        } header: { Label(BrowserSearchEngine.group, systemImage: "magnifyingglass").id(BrowserSearchEngine.group) }
        Section {
            SettingsField(title: ProjectSendChannel.settingTitle, detail: preferences.projectChannelHint) {
                HStack {
                    HoverHelpIcon(label: ProjectSendChannel.settingTitle, message: ProjectSendChannel.help).frame(width: 16, height: 16)
                    Picker(ProjectSendChannel.settingTitle, selection: preferences.choiceBinding(ProjectSendChannel.key)) {
                        ForEach(ProjectSendChannel.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
        } header: { Label(ProjectSendChannel.group, systemImage: "bubble.left.and.bubble.right").id(ProjectSendChannel.group) }
    }

    private func header(_ key: String, _ symbol: String) -> some View {
        let title = settingsText(key)
        return Label(title, systemImage: symbol).id(title)
    }
    private func toggle(_ titleKey: String, _ key: String) -> some View {
        let title = settingsText(titleKey)
        return SettingsField(title: title) { Toggle(title, isOn: preferences.toggleBinding(key)).labelsHidden().toggleStyle(.switch) }
    }
}
