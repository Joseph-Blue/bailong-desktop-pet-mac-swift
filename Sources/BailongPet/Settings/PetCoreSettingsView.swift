import SwiftUI

final class PetCoreMonitor: ObservableObject {
    static let shared = PetCoreMonitor()
    @Published var status = "尚未连接"
    var retry: () -> Void = {}
}

struct PetCoreSettingsView: View {
    @ObservedObject private var monitor = PetCoreMonitor.shared
    var body: some View {
        SettingsField(title:"核心连接",detail:monitor.status) {
            Button("重新连接") {monitor.retry()}
        }
        HookControls().frame(minHeight:32)
    }

    private struct HookControls: NSViewRepresentable {
        func makeNSView(context: Context) -> ProjectHooksView {
            let view = ProjectHooksView(binary:PetCoreSessions.binary,installer:PetCoreSessions.installer)
            view.codexExecutable = CodexConnection.executable
            view.restore()
            return view
        }
        func updateNSView(_ nsView: ProjectHooksView, context: Context) {}
    }
}
