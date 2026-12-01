import SwiftUI

final class SettingsNavigation: ObservableObject {
    @Published var section = SettingsSection.general
    @Published var page: AnyView?
    @Published var searching = false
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
            PetSidebarList(items: SettingsSection.allCases, id: \.self, title: \.title, selection: navigation.section, select: select) { section in
                Label(section.title, systemImage: section.symbol)
            }
            .accessibilityLabel(L10n.text(.settings, "settingsWindow.text"))

            Divider()
            VStack(spacing: 6) {
                footerButton(L10n.text(.settings, "settingsWindow.resetButton"), action: restorePage)
                    .disabled(!navigation.canResetPage)
                footerButton(L10n.text(.settings, "settingsWindow.resetAll"), role: .destructive, action: restoreAll)
                footerButton(L10n.text(.settings, "settingsWindow.closeButton"), action: close)
                    .accessibilityLabel(L10n.text(.settings, "settingsWindow.text.2"))
            }
            .buttonStyle(PetRegularButtonStyle())
            .buttonBorderShape(.roundedRectangle(radius: 8))
            .controlSize(.large)
            .padding(10)
        }
    }

    private func footerButton(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title).frame(maxWidth: .infinity, minHeight: 22)
        }
    }
}

struct SettingsWindowContent: View {
    @ObservedObject var navigation: SettingsNavigation
    let sidebar: SettingsSidebar
    let results: SettingsResultsModel
    let searchField: NSSearchField

    var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min:180,ideal:200,max:260)
        } detail: {
            ZStack {
                navigation.page.opacity(navigation.searching ? 0 : 1)
                    .allowsHitTesting(!navigation.searching).accessibilityHidden(navigation.searching)
                if navigation.searching { SettingsResultsView(model:results) }
            }.frame(minWidth:560)
            .toolbar {
                ToolbarItem(placement:.primaryAction) {
                    NativeControl(view:searchField).frame(width:240)
                }
            }
        }.modifier(PetTheme())
    }
}
