import SwiftUI

final class PetCoreMonitor: ObservableObject {
    static let shared = PetCoreMonitor()
    @Published var status = "尚未连接"
    var retry: () -> Void = {}
}

struct PetCoreSettingsView: View {
    @ObservedObject private var monitor = PetCoreMonitor.shared
    @StateObject private var hooks: ProjectHooks = {
        let hooks = ProjectHooks(binary: PetCoreSessions.binary, installer: PetCoreSessions.installer)
        hooks.codexExecutable = CodexConnection.executable
        hooks.folderAccessMessage = WorkspaceReadFailure.permissionMessage(for:)
        return hooks
    }()
    var body: some View {
        SettingsField(title:"核心连接",detail:monitor.status) {
            Button("重新连接") {monitor.retry()}
        }
        VStack(alignment: .leading) {
            ProjectHooksView(hooks: hooks)
            if hooks.needsFolderAccess {
                HStack {
                    FolderPermissionSettingsButton()
                    Button(L10n.text(.settings,"systemPermissions.unavailable.2"), action: hooks.recheckHooks)
                }
            }
        }.onAppear { hooks.restore() }
    }
}
