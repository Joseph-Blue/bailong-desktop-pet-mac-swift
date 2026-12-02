import SwiftUI

struct ProjectHooksView: View {
    @ObservedObject var hooks: ProjectHooks

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment:.leading,spacing:3) {
                Text("项目 Hook")
                Text(hooks.status).font(.caption).lineSpacing(3).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
            }.frame(maxWidth:.infinity,alignment:.leading).help(hooks.detail)
            Menu("管理") {
                Button("重新检查", action: hooks.recheckHooks).disabled(!hooks.canRecheck)
                Button("选择项目并检查…", action: hooks.selectHookProject)
                Button("登记项目 Hook…", action: hooks.installHooks)
            }.menuStyle(.button).buttonStyle(.bordered).menuIndicator(.visible).tint(.primary)
                .accessibilityLabel("管理项目 Hook").disabled(hooks.checkingHooks).fixedSize()
        }
    }
}

final class ProjectHooks: NSObject, ObservableObject, NSMenuItemValidation {
    let binary: URL
    let installer: URL
    @Published private(set) var status = "请选择要检查的项目"
    @Published private(set) var detail = ""
    @Published private(set) var needsFolderAccess = false
    @Published private(set) var checkingHooks = false
    private var hookProject: URL?
    var canRecheck: Bool { !checkingHooks && hookProject != nil }
    var codexExecutable: (() throws -> URL)?
    var folderAccessMessage: ((URL) -> String?)?

    init(binary: URL, installer: URL? = nil) {
        self.binary = binary
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        self.installer = installer ?? executable.deletingLastPathComponent().appendingPathComponent("install-hooks.py")
    }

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
        needsFolderAccess = false
        hookProject = project
        UserDefaults.standard.set(project, forKey: "CodexPetHookProject")
        status = project.lastPathComponent + (install ? " · 正在登记…" : " · 正在检查…")
        detail = project.path
        let binary = self.binary, script = self.installer, folderAccessMessage = self.folderAccessMessage
        let cli = Result { try codexExecutable?() }
        DispatchQueue.global(qos: .userInitiated).async {
            func run(_ options: [String]) throws -> String {
                let process = Process(), output = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                process.currentDirectoryURL = URL(fileURLWithPath: "/", isDirectory: true)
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
            var accessMessage: String?
            do {
                if install { _ = try run([]) }
                result = try run(["--check"])
            } catch {
                result = error.localizedDescription
                accessMessage = folderAccessMessage?(project)
            }
            let denied = accessMessage != nil
            let message = project.lastPathComponent + " · " + (accessMessage ?? result)
            DispatchQueue.main.async {
                self.checkingHooks = false
                self.status = message
                self.detail = project.path + "\n" + result
                self.needsFolderAccess = denied
            }
        }
    }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(recheckHooks) { return canRecheck }
        return !checkingHooks
    }
}
