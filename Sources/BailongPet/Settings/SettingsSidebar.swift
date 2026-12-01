import SwiftUI

final class SettingsNavigation: ObservableObject {
    @Published var section = SettingsSection.general
    @Published var canResetPage = true
}

struct SettingsSidebar: View {
    @ObservedObject var navigation: SettingsNavigation
    let select: (SettingsSection) -> Void
    let restorePage: () -> Void
    let restoreAll: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            List(selection: Binding<SettingsSection?>(
                get: { navigation.section },
                set: { if let section = $0 { select(section) } }
            )) {
                ForEach(SettingsSection.allCases, id: \.self) { section in
                    Label(section.title, systemImage: section.symbol)
                        .tag(section)
                }
            }
            .listStyle(.sidebar)
            .accessibilityLabel(L10n.text(.settings, "settingsWindow.text"))

            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Button(L10n.text(.settings, "settingsWindow.resetButton"), action: restorePage)
                    .disabled(!navigation.canResetPage)
                Button(L10n.text(.settings, "settingsWindow.resetAll"), role: .destructive, action: restoreAll)
                Button(L10n.text(.settings, "settingsWindow.closeButton"), action: close)
                    .accessibilityLabel(L10n.text(.settings, "settingsWindow.text.2"))
            }
            .controlSize(.small)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
        .modifier(PetAccentTint())
    }
}
