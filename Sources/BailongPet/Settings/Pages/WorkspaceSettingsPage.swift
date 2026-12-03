import SwiftUI

final class WorkspaceSettingsActions {
    let preferences: PetPreferences
    unowned let window: NSWindow
    let actions: SettingsActions
    init(preferences: PetPreferences, window: NSWindow, actions: SettingsActions) {
        self.preferences = preferences
        self.window = window
        self.actions = actions
    }
    func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
        panel.directoryURL = preferences.defaultWorkspace; panel.prompt = L10n.text(.settings,"workspace.chooseDirectory.text")
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard let self,response == .OK,let directory = panel.url else {return}
            let path = directory.standardizedFileURL.path
            self.preferences.set(path == LocalStorage.workspace.path ? "" : path,for:"defaultWorkspace")
        }
    }
    func confirmClear() {
        guard !actions.clearingWorkspace else {return}
        window.makeFirstResponder(nil)
        PetDialog(L10n.text(.settings,"workspace.confirmClear.messageText"),
            message:L10n.text(.settings,"workspace.confirmClear.informativeText")+LocalStorage.workspace.path,
            buttons:[L10n.text(.conversation,"chatWindow.renameConversation.button.2"),L10n.text(.settings,"workspace.confirmClear.button.2")],
            primary:nil,cancel:0,destructive:1).present(on:window) { [weak self] response in
            guard let self,response == .alertSecondButtonReturn else {return}
            guard let clear = self.actions.onClearDefaultWorkspace else {
                showError(L10n.text(.settings,"workspace.confirmClear.error"),PetFailure(message:L10n.text(.settings,"settingsWindow.settingsPanel.message")))
                return
            }
            self.actions.clearingWorkspace = true
            clear { [actions = self.actions] result in
                actions.clearingWorkspace = false
                if case .failure(let error) = result {showError(L10n.text(.settings,"workspace.confirmClear.error"),error)}
            }
        }
    }
}

struct AdvancedSettingsView: View {
    @ObservedObject var preferences: PetPreferences
    let workspace: WorkspaceSettingsActions
    @ObservedObject var actions: SettingsActions
    let recoveryReason: String?
    let exportHistory: () -> Void
    let reloadHistory: () -> Void
    let exportSettings: () -> Void
    let importSettings: () -> Void
    let clearData: () -> Void
    let clearCache: () -> Void
    @ViewState private var generation = 0
    @ViewState private var usage: LocalStorageUsage?
    @ViewState private var failure: String?

    var body: some View {
        Section {
            let directory = preferences.defaultWorkspace
            SettingsField(title: settingsText("search.add.text.74"),detail: directory.path) {
                HStack {
                    Button(settingsText("workspace.open")) { FinderFileReveal.openDirectory(directory) }
                    Button(settingsText("workspace.choose"), action: workspace.chooseDirectory)
                }
            }
            SettingsField(title: settingsText("search.add.text.75")) {
                Button(settingsText("workspace.restore")) { preferences.reset(["defaultWorkspace"]) }
                    .disabled(preferences.string("defaultWorkspace").isEmpty)
            }
            SettingsField(title: settingsText("search.add.text.76"),detail: settingsText("workspace.render.text.5") + LocalStorage.workspace.path) {
                Button(settingsText(actions.clearingWorkspace ? "workspace.cleanup" : "workspace.cleanup.2"), role: .destructive, action: workspace.confirmClear)
                    .disabled(actions.clearingWorkspace)
            }
        } header: { heading("search.add.text.73","folder") } footer: { Text(settingsText("workspace.render.text.6")) }
        if let recoveryReason {
            Section {
                action("settingsWindow.advanced.text.2","settingsWindow.general.button", perform: exportHistory)
                action("settingsWindow.advanced.text.3","settingsWindow.advanced.button", perform: reloadHistory)
            } header: { heading("settingsWindow.advanced.text","arrow.counterclockwise") } footer: { Text(recoveryReason) }
        }
        Section {
            action("search.add.text.70","settingsWindow.general.button", detail:"settingsWindow.advanced.text.6", perform:exportSettings)
            action("search.add.text.71","settingsWindow.advanced.button.4", detail:"settingsWindow.advanced.button.3", perform:importSettings)
        } header: { heading("search.add.text.69","doc.badge.gearshape") }
        Section {
            Text(summary).font(.caption).foregroundStyle(.secondary)
            sizeRow("search.add.text.79",bytes:usage?.data,detail:"settingsWindow.advanced.text.9")
            sizeRow("search.add.text.80",bytes:usage?.workspace)
            sizeRow("search.add.text.81",bytes:usage?.cache)
            action("search.add.text.82","settingsWindow.dataButton",role:.destructive,perform:clearData)
            action("search.add.text.83","settingsWindow.cacheButton",role:.destructive,perform:clearCache)
            SettingsField(title:settingsText("search.add.text.84"),detail:Paths.data.path) {
                Button(settingsText("settingsWindow.advanced.button.5")) {
                    if !NSWorkspace.shared.open(Paths.data) { showError(settingsText("settingsWindow.advanced.button.6"),PetFailure(message:Paths.data.path)) }
                }
            }
        } header: {
            HStack {
                heading("search.add.text.78","internaldrive")
                Spacer()
                Button(settingsText("settingsWindow.advanced.button.7")) { generation += 1 }.controlSize(.small)
            }
        }
        .onChange(of: actions.clearingWorkspace) { _, clearing in
            if !clearing { generation += 1 }
        }
        .task(id:generation, priority:.utility) {
            do {
                let reading = try await LocalStorage.usage()
                try Task.checkCancellation()
                usage = reading
                failure = nil
            } catch {
                guard !Task.isCancelled else { return }
                usage = nil
                failure = error.localizedDescription
            }
        }
    }
    private var summary: String {
        if let failure { return settingsText("settingsWindow.advanced.text.17") + failure }
        if let usage { return settingsText("settingsWindow.advanced.text.15") + ByteCountFormatter.string(fromByteCount:usage.total,countStyle:.file) + settingsText("settingsWindow.advanced.text.16") }
        return settingsText("settingsWindow.total")
    }
    private func sizeRow(_ title: String,bytes: Int64?,detail: String? = nil) -> some View {
        SettingsField(title:settingsText(title),detail:detail.map(settingsText)) {
            Text(bytes.flatMap { usage?.description($0) } ?? settingsText(failure == nil ? "settingsWindow.data" : "settingsWindow.advanced.text.18"))
        }
    }
    private func heading(_ key: String,_ symbol: String) -> some View {
        SettingsGroupHeading(settingsText(key), systemImage: symbol)
    }
    private func action(_ title: String,_ button: String,detail: String? = nil,role: ButtonRole? = nil,perform: @escaping () -> Void) -> some View {
        SettingsField(title:settingsText(title),detail:detail.map(settingsText)) { Button(settingsText(button),role:role,action:perform) }
    }
}
