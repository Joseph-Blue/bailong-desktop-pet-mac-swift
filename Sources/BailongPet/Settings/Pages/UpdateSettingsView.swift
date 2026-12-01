import SwiftUI

struct UpdateSettingsView: View {
    @ObservedObject var preferences: PetPreferences
    @ViewState private var record = UpdateChecker.shared.recordText
    @ViewState private var lastCheck = UpdateChecker.shared.lastCheckText

    var body: some View {
        Section {
            SettingsField(title: settingsText("search.add.text.108")) { Text(Paths.version) }
            SettingsField(title: settingsText("search.add.text.109")) {
                Button(settingsText("settingsWindow.checkUpdate")) { UpdateWindow.show() }.buttonStyle(.borderedProminent)
            }
            SettingsField(title: settingsText("search.add.text.110")) {
                Button(settingsText("settingsWindow.updates.button")) {
                    if !NSWorkspace.shared.open(UpdateChecker.releases) {
                        showError(settingsText("settingsWindow.updates.error"), PetFailure(message: UpdateChecker.releases.absoluteString))
                    }
                }
            }
        } header: { header("search.add.text.107", "info.circle") }
        Section {
            let title = settingsText("search.add.text.113")
            SettingsField(title: title, detail: settingsText("settingsWindow.automaticallyCheckUpdates.detail")) {
                Toggle(title, isOn: preferences.toggleBinding("automaticallyCheckUpdates")).labelsHidden().toggleStyle(.switch)
            }
        } header: { header("search.add.text.112", "arrow.triangle.2.circlepath") }
        Section {
            SettingsField(title: settingsText("search.add.text.116"), detail: record) { Text(lastCheck) }
        } header: { header("search.add.text.115", "clock.arrow.circlepath") }
        .onReceive(NotificationCenter.default.publisher(for: UpdateChecker.didChange)) { _ in
            record = UpdateChecker.shared.recordText
            lastCheck = UpdateChecker.shared.lastCheckText
        }
    }

    private func header(_ key: String, _ symbol: String) -> some View {
        let title = settingsText(key)
        return Label(title, systemImage: symbol).id(title)
    }
}
