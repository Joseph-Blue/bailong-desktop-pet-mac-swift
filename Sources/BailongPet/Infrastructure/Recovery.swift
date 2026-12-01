import SwiftUI

// 仅使用明确列出的诊断字段，不将错误 userInfo、对话、路径或凭证拼入报告。
struct RecoveryReport {
    let title: String
    let message: String
    let module: String
    let operation: String
    var error: Error?
    var facts: [String] = []
    let date = Date()
    var text: String {
        var lines = [PetPreferences.shared.appName+L10n.text(.diagnostics,"recovery.lines"), L10n.text(.diagnostics,"recovery.lines.2")+Paths.version,
                     L10n.text(.diagnostics,"recovery.recoveryReport.text")+ProcessInfo.processInfo.operatingSystemVersionString,
                     L10n.text(.diagnostics,"recovery.recoveryReport.text.2")+architecture, L10n.text(.diagnostics,"recovery.recoveryReport.text.3")+date.formatted(date:.numeric,time:.standard),
                     L10n.text(.diagnostics,"recovery.recoveryReport.text.4")+module, L10n.text(.diagnostics,"recovery.recoveryReport.text.5")+operation, L10n.text(.diagnostics,"recovery.recoveryReport.text.6")+title, L10n.text(.diagnostics,"recovery.recoveryReport.text.7")+message]
        if let error {
            let value = error as NSError
            let allowed = [NSCocoaErrorDomain,NSPOSIXErrorDomain,NSURLErrorDomain,"AVFoundationErrorDomain","NSOSStatusErrorDomain"]
            lines += [L10n.text(.diagnostics,"recovery.recoveryReport.text.8")+String(reflecting:type(of:error)),
                      L10n.text(.diagnostics,"recovery.recoveryReport.text.9")+(allowed.contains(value.domain) ? value.domain : L10n.text(.diagnostics,"recovery.recoveryReport.text.10")),L10n.format(.diagnostics,"recovery.recoveryReport.text.11",String(describing:value.code))]
            if let settings = error as? PlaybackSettingsError {lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.12")+settings.key)}
            if let decoding = error as? DecodingError {
                switch decoding {
                case .dataCorrupted: lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.13"))
                case .keyNotFound: lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.14"))
                case .typeMismatch: lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.15"))
                case .valueNotFound: lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.16"))
                @unknown default: lines.append(L10n.text(.diagnostics,"recovery.recoveryReport.text.17"))
                }
            }
        }
        return (lines+facts).joined(separator:"\n")
    }
    private var architecture: String {
        #if arch(arm64)
        return "arm64 / Apple Silicon"
        #else
        return "x86_64 / Intel"
        #endif
    }
}

// 含退出按钮：Return 与小键盘 Enter 均不触发操作，Esc 仅收起窗口。
private final class RecoveryPanel: NSWindow {
    override func performKeyEquivalent(with event:NSEvent) -> Bool {
        if event.type == .keyDown && [36,76].contains(event.keyCode) {return true}
        return super.performKeyEquivalent(with:event)
    }
    override func keyDown(with event:NSEvent) {
        if [36,76].contains(event.keyCode) {return}
        if event.keyCode == 53 {performClose(nil); return}
        super.keyDown(with:event)
    }
}

final class RecoveryWindow: NSObject, NSWindowDelegate {
    private static var windows = [String:RecoveryWindow]()
    static var quit: () -> Void = {NSApp.terminate(nil)}
    static func show(id:String, report:RecoveryReport, actionTitle:String, action:@escaping () -> Void) {
        let existed = windows[id] != nil
        let controller = windows[id] ?? RecoveryWindow()
        windows[id] = controller
        let model = controller.model
        model.report = report
        model.actionTitle = actionTitle
        model.activity = model.retrying ? L10n.text(.diagnostics,"recovery.show.text") + report.date.formatted(date:.omitted,time:.standard) : ""
        model.retrying = false
        controller.recoveryAction = action
        if !existed {controller.present(takeFocus:false)}
    }
    static func resolve(_ id:String) {
        guard let controller = windows.removeValue(forKey:id) else {return}
        controller.window.close()
    }
    static func revealAll() {
        let controllers = Array(windows.values)
        for controller in controllers.dropFirst() {
            if controller.window.isMiniaturized {controller.window.deminiaturize(nil)}
            controller.present(takeFocus:false)
        }
        controllers.first?.present(takeFocus:true)
    }
    static var hasIssues: Bool {!windows.isEmpty}

    private let window = RecoveryPanel(contentRect:NSRect(x:0,y:0,width:680,height:480),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
    private let model = RecoveryDisplay()
    private var recoveryAction:() -> Void = {}
    override private init() {
        super.init()
        window.title = L10n.text(.app,"application.installMenuBar.menuItem.7"); window.isReleasedWhenClosed = false; window.delegate = self
        window.contentMinSize = NSSize(width:580,height:420); window.collectionBehavior = [.fullScreenNone]
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.contentViewController = NSHostingController(rootView: RecoveryView(model:model,
            retry:{ [weak self] in self?.retryRecovery() },quit:{ RecoveryWindow.quit() }))
        window.center()
    }
    private func retryRecovery() {
        guard !model.retrying else {return}
        model.retrying = true; model.activity = L10n.text(.diagnostics,"recovery.retryRecovery.text")
        window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        // 成功由 resolve 收起窗口，失败由 show 更新报告及重新启用按钮；不伪造恢复成功。
        DispatchQueue.main.async { [weak self] in self?.recoveryAction() }
    }
    private func present(takeFocus:Bool) {
        if takeFocus {
            InterfaceWindows.shared.focus(window)
        } else {
            InterfaceWindows.shared.opened(window)
            if !window.isVisible && !window.isMiniaturized {window.orderFront(nil)}
        }
    }
    func windowWillClose(_ notification:Notification) {NSApp.removeWindowsItem(window)}
}

private final class RecoveryDisplay: ObservableObject {
    @Published var report: RecoveryReport?
    @Published var actionTitle = ""
    @Published var activity = ""
    @Published var retrying = false
}

private struct RecoveryView: View {
    @ObservedObject var model: RecoveryDisplay
    let retry: () -> Void
    let quit: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            if let report = model.report {
                HStack(alignment:.top,spacing:12) {
                    Image(systemName:"exclamationmark.triangle").font(.title).foregroundStyle(Color(nsColor:StatusTextColor.red))
                        .accessibilityLabel(L10n.text(.diagnostics,"recovery.icon"))
                    VStack(alignment:.leading,spacing:5) {
                        Text(report.title).font(.title3.bold())
                        Text(report.message).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(L10n.text(.diagnostics,"recovery.lines")).font(.headline)
                    Spacer()
                    Text(model.activity).font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    Text(report.text).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                        .frame(maxWidth:.infinity, alignment:.leading).padding(8)
                }.background(.background).accessibilityLabel(L10n.text(.diagnostics,"recovery.text"))
                HStack {
                    ReportCopyButton(title:L10n.text(.diagnostics,"recovery.show.title"),value:{ report.text },didCopy:{ _ in })
                    Link(destination:UpdateChecker.repository.appendingPathComponent("issues/new")) {
                        Label(L10n.text(.diagnostics,"recovery.issue"),systemImage:"arrow.up.right.square")
                    }.petAccentTint().help(L10n.text(.diagnostics,"recovery.text.2"))
                    Spacer()
                    Button(L10n.text(.diagnostics,"recovery.quit"),role:.destructive,action:quit)
                    Button(model.actionTitle,action:retry).buttonStyle(.borderedProminent).petAccentTint().disabled(model.retrying)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).padding(20).modifier(PetTheme())
    }
}
