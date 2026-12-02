import SwiftUI
import Carbon

enum FinderAutomationPermission {
    private static let queue = DispatchQueue(label:L10n.text(.settings,"systemPermissions.queue.label"),qos:.userInitiated)
    enum State {
        case allowed, notRequested, denied, unavailable(OSStatus)
        var title:String {
            switch self {
            case .allowed:return L10n.text(.settings,"systemPermissions.allowed")
            case .notRequested:return L10n.text(.settings,"systemPermissions.notRequested")
            case .denied:return L10n.text(.settings,"systemPermissions.denied")
            case .unavailable(let code):return code == procNotFound ? L10n.text(.settings,"systemPermissions.state.text") : L10n.format(.settings,"systemPermissions.unavailable",String(describing:code))
            }
        }
    }
    static func check(ask:Bool,completion:@escaping (State) -> Void) {
        queue.async {
            let target = NSAppleEventDescriptor(bundleIdentifier:"com.apple.finder")
            let code = AEDeterminePermissionToAutomateTarget(target.aeDesc,typeWildCard,typeWildCard,ask)
            let state:State
            switch code {
            case noErr:state = .allowed
            case OSStatus(errAEEventWouldRequireUserConsent):state = .notRequested
            case OSStatus(errAEEventNotPermitted):state = .denied
            default:state = .unavailable(code)
            }
            DispatchQueue.main.async {completion(state)}
        }
    }
}

enum SystemPermissionSettings {
    static func open(_ pane:String) {
        let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?"+pane)!
        if !NSWorkspace.shared.open(url) {showError(L10n.text(.settings,"systemPermissions.open.error"),PetFailure(message:L10n.text(.settings,"systemPermissions.open.message")))}
    }
}

struct FolderPermissionSettingsButton: View {
    var body: some View {
        Button(L10n.text(.workspace,"workspace.access.settings")) { SystemPermissionSettings.open("Privacy_FilesAndFolders") }
    }
}

// 状态查询不请求授权；只有明确点击按钮才触发系统授权。
struct FinderPermissionView: View {
    let window: NSWindow
    @ViewState private var state: FinderAutomationPermission.State?
    @ViewState private var checking = false

    private var buttonTitle: String {
        switch state {
        case .allowed?, .denied?: return settingsText("settingsWindow.general.button.6")
        case .unavailable?: return settingsText("systemPermissions.unavailable.2")
        default: return settingsText("systemPermissions.button")
        }
    }
    var body: some View {
        HStack {
            let status = state?.title ?? settingsText("systemPermissions.finderPermissionControl.text")
            Text(status).font(.caption).foregroundStyle(.secondary)
                .accessibilityLabel(settingsText("systemPermissions.check.text") + status)
            Button(buttonTitle) {
                switch state {
                case .allowed?, .denied?: SystemPermissionSettings.open("Privacy_Automation")
                case .notRequested?: check(ask: true)
                default: check(ask: false)
                }
            }.disabled(checking)
        }
        .onAppear { check(ask: false) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification, object: window)) { _ in check(ask: false) }
    }
    private func check(ask: Bool) {
        guard !checking else { return }
        checking = true
        FinderAutomationPermission.check(ask: ask) { result in
            state = result
            checking = false
        }
    }
}
