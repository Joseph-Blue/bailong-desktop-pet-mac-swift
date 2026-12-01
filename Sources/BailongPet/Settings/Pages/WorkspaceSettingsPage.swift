import SwiftUI

final class WorkspaceSettingsActions: ObservableObject {
    let preferences: PetPreferences
    unowned let window: NSWindow
    let reload: () -> Void
    let clear: (@escaping (Result<Void,Error>) -> Void) -> Void
    @Published private(set) var clearing = false
    init(preferences: PetPreferences, window: NSWindow, reload: @escaping () -> Void,
         clear: @escaping (@escaping (Result<Void,Error>) -> Void) -> Void) {
        self.preferences = preferences
        self.window = window
        self.reload = reload
        self.clear = clear
    }
    func chooseDirectory() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
        panel.directoryURL = preferences.defaultWorkspace; panel.prompt = L10n.text(.settings,"workspace.chooseDirectory.text")
        PanelPresentation.present(panel,relativeTo:window) { [weak self] response in
            guard let self,response == .OK,let directory = panel.url else {return}
            let path = directory.standardizedFileURL.path
            self.preferences.set(path == LocalStorage.workspace.path ? "" : path,for:"defaultWorkspace")
            self.reload()
        }
    }
    func confirmClear() {
        guard !clearing else {return}
        window.makeFirstResponder(nil)
        let alert = NSAlert(); alert.alertStyle = .warning
        alert.messageText = L10n.text(.settings,"workspace.confirmClear.messageText")
        alert.informativeText = L10n.text(.settings,"workspace.confirmClear.informativeText")+LocalStorage.workspace.path
        alert.addButton(withTitle:L10n.text(.conversation,"chatWindow.renameConversation.button.2"))
        alert.addButton(withTitle:L10n.text(.settings,"workspace.confirmClear.button.2")).hasDestructiveAction = true
        alert.beginDangerousSheet(for:window) { [weak self] response in
            guard let self,response == .alertSecondButtonReturn else {return}
            self.clearing = true; self.reload()
            self.clear { [weak self] result in
                guard let self else {return}
                self.clearing = false; self.reload()
                if case .failure(let error) = result {showError(L10n.text(.settings,"workspace.confirmClear.error"),error)}
            }
        }
    }
}

struct AdvancedSettingsView: View {
    @ObservedObject var preferences: PetPreferences
    @ObservedObject var workspace: WorkspaceSettingsActions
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
                Button(settingsText(workspace.clearing ? "workspace.cleanup" : "workspace.cleanup.2"), role: .destructive, action: workspace.confirmClear)
                    .disabled(workspace.clearing)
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
        .task(id:generation) {
            let result = await Task.detached(priority:.utility) { Result { try LocalStorage.usage() } }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let result): usage = result; failure = nil
            case .failure(let error): usage = nil; failure = error.localizedDescription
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
        Label(settingsText(key),systemImage:symbol).id(settingsText(key))
    }
    private func action(_ title: String,_ button: String,detail: String? = nil,role: ButtonRole? = nil,perform: @escaping () -> Void) -> some View {
        SettingsField(title:settingsText(title),detail:detail.map(settingsText)) { Button(settingsText(button),role:role,action:perform) }
    }
}
