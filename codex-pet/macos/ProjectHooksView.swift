import AppKit

final class ProjectHooksView: NSStackView, NSMenuItemValidation {
    let binary: URL
    let installer: URL
    let hookStatus = NSTextField(wrappingLabelWithString: "请选择要检查的项目")
    private(set) var checkingHooks = false
    private var hookProject: URL?

    var codexExecutable: (() throws -> URL)?

    init(binary: URL, installer: URL? = nil) {
        self.binary = binary
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        self.installer = installer ?? executable.deletingLastPathComponent().appendingPathComponent("install-hooks.py")
        super.init(frame: .zero)
        let actions = NSPopUpButton(frame: .zero, pullsDown: true)
        actions.menu = hookMenu()
        actions.menu?.insertItem(withTitle: "项目 Hook", action: nil, keyEquivalent: "", at: 0)
        actions.setAccessibilityLabel("项目 Hook")
        hookStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hookStatus.isSelectable = true
        alignment = .firstBaseline
        addArrangedSubview(actions)
        addArrangedSubview(hookStatus)
    }
    required init?(coder: NSCoder) { fatalError() }

    func restore() {
        hookProject = UserDefaults.standard.url(forKey: "CodexPetHookProject")
        if hookProject == nil, FileManager.default.currentDirectoryPath != "/" {
            hookProject = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        }
        recheckHooks()
    }
    private func chooseProject(_ title: String, message: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = hookProject
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func hookMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, selector) in [("重新检查", #selector(recheckHooks)), ("选择项目并检查…", #selector(selectHookProject)),
                                  ("登记项目 Hook…", #selector(installHooks))] {
            menu.addItem(withTitle: title, action: selector, keyEquivalent: "").target = self
        }
        return menu
    }
    @objc func recheckHooks() {
        if let project = hookProject { updateHooks(project, install: false) }
    }
    @objc func selectHookProject() {
        if let project = chooseProject("选择要检查 Hook 的项目") { updateHooks(project, install: false) }
    }
    @objc func installHooks() {
        if let project = chooseProject("登记项目 Hook", message: "同一仓库的工作树共用这份 Hook 配置。") {
            updateHooks(project, install: true)
        }
    }
    func updateHooks(_ project: URL, install: Bool) {
        guard !checkingHooks else { return }
        checkingHooks = true
        hookProject = project
        UserDefaults.standard.set(project, forKey: "CodexPetHookProject")
        hookStatus.stringValue = project.lastPathComponent + (install ? " · 正在登记…" : " · 正在检查…")
        hookStatus.toolTip = project.path
        let binary = self.binary, script = self.installer
        let cli = Result { try codexExecutable?() }
        DispatchQueue.global(qos: .userInitiated).async {
            func run(_ options: [String]) throws -> String {
                let process = Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.arguments = [script.path, project.path, "--binary", binary.path] + options
                if let url = try cli.get() {
                    var env = ProcessInfo.processInfo.environment
                    env["CODEX_PET_CLI"] = url.path
                    process.environment = env
                }
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = output; process.standardError = output
                try process.run()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                process.waitUntilExit()
                guard process.terminationStatus == 0 else {
                    throw NSError(domain: "CodexPetHooks", code: Int(process.terminationStatus),
                                  userInfo: [NSLocalizedDescriptionKey: text.isEmpty ? "脚本退出码 \(process.terminationStatus)" : text])
                }
                return text
            }
            let result: String
            do {
                if install { _ = try run([]) }
                result = try run(["--check"])
            } catch { result = error.localizedDescription }
            let message = project.lastPathComponent + " · " + result
            DispatchQueue.main.async {
                self.checkingHooks = false
                self.hookStatus.stringValue = message
                self.hookStatus.toolTip = project.path + "\n" + result
            }
        }
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(recheckHooks) { return !checkingHooks && hookProject != nil }
        return !checkingHooks
    }
}
