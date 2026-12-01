import AppKit

// Run next to the packaged install-hooks.py with CODEX_PET_CLI pointing at the test fixture.
@main enum HookUITest {
    static func main() throws {
        _ = NSApplication.shared
        let pipe = CorePipe(URL(fileURLWithPath: "/bin/cat"), [])
        var received = false
        try pipe.run(receive: { received = $0["event"] as? String == "ready" }, ended: { _ in })
        try pipe.send(["event":"ready"])
        let limit = Date().addingTimeInterval(2)
        while !received && Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(received, "气泡须在核心连接打开时就收到短消息")
        pipe.close()
        let project = URL(fileURLWithPath: CommandLine.arguments[1])
        let binary = URL(fileURLWithPath: CommandLine.arguments[2])
        let view = ProjectHooksView(binary: binary)
        let previous = UserDefaults.standard.object(forKey: "CodexPetHookProject")
        defer { UserDefaults.standard.set(previous, forKey: "CodexPetHookProject") }
        let menu = view.hookMenu()
        let refresh = menu.item(withTitle: "重新检查")!
        precondition(menu.items.allSatisfy { $0.target === view && view.responds(to: $0.action) })
        precondition(!view.validateMenuItem(refresh))

        func expect(_ text: String) {
            let until = Date().addingTimeInterval(14)
            while view.checkingHooks && Date() < until {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            precondition(!view.checkingHooks && view.hookStatus.stringValue.contains(text), view.hookStatus.stringValue)
            print(view.hookStatus.stringValue)
        }
        func recheck(_ state: String, _ message: String) throws {
            try state.write(to: project.appendingPathComponent("fixture-state"), atomically: true, encoding: .utf8)
            precondition(NSApp.sendAction(refresh.action!, to: refresh.target, from: refresh))
            expect(message)
        }
        view.updateHooks(project, install: false)
        expect("未发现桌宠 Hook")
        view.updateHooks(project, install: true)
        expect("待信任 7 项")
        try recheck("partial", "缺少 Stop")
        try recheck("disabled", "已停用 7 项")
        try recheck("trusted", "就绪 7/7")
        try recheck("error", "读取测试错误")
    }
}
