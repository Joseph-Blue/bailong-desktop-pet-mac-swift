import AppKit
import Darwin

// Queue 只接纳文本。轮次仍由已加载原会话的桌面端启动和控制。
enum DesktopQueue {
    private static let wakeRoute = URL(string:"codex://threads/wake")!

    enum Waiting:LocalizedError {
        case desktop, queue
        var errorDescription:String? {
            switch self {
            case .desktop:return L10n.text(.conversation,"desktopQueue.desktop")
            case .queue:return L10n.text(.conversation,"desktopQueue.queue")
            }
        }
    }
    enum SubmissionError:LocalizedError {
        case sharedDaemonRequired
        case unconfirmed(String)

        var errorDescription:String? {
            switch self {
            case .sharedDaemonRequired: return L10n.text(.conversation,"desktopQueue.submit.sharedDaemonRequired")
            case .unconfirmed(let reason): return L10n.text(.conversation,"desktopQueue.submit.message")+reason
            }
        }
    }
    struct Destination {
        let app:NSRunningApplication
        let cli:URL
        let store:URL

        static func running() throws -> Self {
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier:"com.openai.codex").filter {!$0.isTerminated}
            if apps.isEmpty {throw Waiting.desktop}
            guard apps.count == 1,let app = apps.first,let bundle = app.bundleURL else {
                throw PetFailure(message:L10n.text(.conversation,"desktopQueue.running.message"))
            }
            let root = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory()+"/.codex"
            return Self(app:app,cli:bundle.appendingPathComponent(CodexConnection.packagedCLI),
                        store:URL(fileURLWithPath:root,isDirectory:true).standardizedFileURL)
        }

        // 返回当前桌面端是否持有这条会话的写锁。
        @discardableResult
        func requireAvailableQueue(for thread:UUID) throws -> Bool {
            let queue = store.appendingPathComponent("queue_1.sqlite")
            guard try Self.processes(using:queue).contains(where:belongsToDesktop) else {
                throw Waiting.queue
            }
            // 队列由各客户端共享。仅目标线程的写锁文件涉及本次投递。
            let lock = store.appendingPathComponent("thread-writer-locks")
                .appendingPathComponent(thread.uuidString.lowercased()+".lock")
            let writers = try Self.processes(using:lock)
            guard writers.allSatisfy(belongsToDesktop) else {
                throw PetFailure(message:L10n.text(.conversation,"desktopQueue.requireAvailableQueue.message"))
            }
            return !writers.isEmpty
        }

        private static func processes(using file:URL) throws -> Set<pid_t> {
            let flags = UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY)
            var pids = [pid_t](repeating:0,count:16)
            while true {
                let capacity = pids.count * MemoryLayout<pid_t>.stride
                let bytes = pids.withUnsafeMutableBytes { buffer in
                    proc_listpidspath(UInt32(PROC_UID_ONLY),getuid(),file.path,flags,buffer.baseAddress,Int32(buffer.count))
                }
                if bytes < 0 {
                    if errno == ENOENT {return []}
                    throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
                }
                if Int(bytes) < capacity {return Set(pids.prefix(Int(bytes)/MemoryLayout<pid_t>.stride))}
                pids = [pid_t](repeating:0,count:pids.count*2)
            }
        }

        func belongsToDesktop(_ process:pid_t) -> Bool {
            guard !app.isTerminated else {return false}
            if process == app.processIdentifier {return true}
            guard let bundle = app.bundleURL else {return false}
            let prefix = bundle.resolvingSymlinksInPath().path+"/"
            var pid = process
            while pid > 1 && pid != app.processIdentifier {
                // 终端、编辑器和桌宠也能启动随附 CLI。父进程链须一直位于当前桌面应用包内。
                var path = [CChar](repeating:0,count:4 * Int(MAXPATHLEN))
                let length = path.withUnsafeMutableBytes {proc_pidpath(pid,$0.baseAddress,UInt32($0.count))}
                guard length > 0,String(cString:path).hasPrefix(prefix) else {return false}
                var info = proc_bsdshortinfo()
                let size = Int32(MemoryLayout.size(ofValue:info))
                guard proc_pidinfo(pid,PROC_PIDT_SHORTBSDINFO,0,&info,size) == size else {return false}
                pid = pid_t(info.pbsi_ppid)
            }
            return pid == app.processIdentifier
        }
    }

    static func prepare(thread:String,previousTurn:String,id:UUID,nextTurn:Bool,destination:@escaping () throws -> Destination,
                        isCurrent:@escaping () -> Bool,completion:@escaping (Result<Destination,Error>) -> Void) {
        func probe(_ pinned:Destination?) {
            guard isCurrent() else {return}
            let candidate = Result {try pinned ?? destination()}
            DispatchQueue.global(qos:.userInitiated).async {
                let ready = candidate.flatMap { target in
                    Result {
                        guard !target.app.isTerminated else {throw PetFailure(message:L10n.text(.conversation,"desktopQueue.probe.message"))}
                        let ownsWriter = try target.requireAvailableQueue(for:id)
                        let mode = try DesktopHistoryReader.requireReplyConversation(thread,previousTurn:previousTurn,
                                                                                    requiredMode:nextTurn ? nil : .start)
                        if mode == .steer && !ownsWriter {
                            throw PetFailure(message:L10n.text(.conversation,"desktopQueue.activeTurnOwner"))
                        }
                        return target
                    }
                }
                DispatchQueue.main.async {
                    guard isCurrent() else {return}
                    if case .failure(let error) = ready,error is Waiting {
                        DispatchQueue.main.asyncAfter(deadline:.now()+1) {probe(try? candidate.get())}
                    } else {completion(ready)}
                }
            }
        }
        probe(nil)
    }

    static func wake(_ thread:UUID,receipt:UUID,destination:Destination? = nil) {
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let target = try destination ?? Destination.running()
                let ownsWriter = try target.requireAvailableQueue(for:thread)
                let id = thread.uuidString.lowercased()
                // Rust 的项目 Hook 也可来自终端。核对实际收件队列及线程归属。
                if destination == nil {
                    guard try ownsWriter || DesktopHistoryReader.createdInDesktop(id,store:target.store) else {return}
                    let queue = try ReadDatabase(target.store.appendingPathComponent("queue_1.sqlite").path)
                    guard try !queue.rows("SELECT 1 FROM queued_items WHERE id=? AND thread_id=?",
                                          [receipt.uuidString.lowercased(),id]).isEmpty else {return}
                }
                DispatchQueue.main.async {
                    guard target.app.bundleIdentifier == "com.openai.codex",!target.app.isTerminated,
                          let bundle = target.app.bundleURL else {
                        reportWake(thread,error:Waiting.desktop)
                        return
                    }
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = false
                    configuration.addsToRecentItems = false
                    configuration.promptsUserIfNeeded = false
                    configuration.allowsRunningApplicationSubstitution = false
                    let url = wakeRoute.appendingPathComponent(id)
                    NSWorkspace.shared.open([url],withApplicationAt:bundle,configuration:configuration) { _,error in
                        reportWake(thread,error:error)
                    }
                }
            } catch {reportWake(thread,error:error)}
        }
    }

    private static func reportWake(_ thread:UUID,error:Error?) {
        guard let monitor = TerminalMonitor.active else {return}
        let context = TerminalMonitor.context(thread.uuidString.lowercased())+"  "
        if let error {
            monitor.write(.desktopQueue,context+L10n.text(.conversation,"desktopQueue.wake.failed")+TerminalMonitor.errorCode(error),.warning)
        } else {
            monitor.write(.desktopQueue,context+L10n.text(.conversation,"desktopQueue.wake.sent"))
        }
    }

    static func receipt(_ data:Data,thread:UUID) -> UUID? {
        let fields = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines).components(separatedBy:" ")
        guard fields.count == 6,fields[0] == "Queued",fields[1] == "message",fields[3] == "for",fields[4] == "thread",
              fields[5].last == ".",UUID(uuidString:String(fields[5].dropLast())) == thread else {return nil}
        return UUID(uuidString:fields[2])
    }

    // 后台持续排空输出。只解析回执和错误行，退出或超时只结束此次命令。
    static func submit(cli:URL,store:URL,thread:UUID,text:String,completion:@escaping (Result<UUID,SubmissionError>) -> Void) throws -> Process {
        let task = Process(), output = Pipe()
        task.executableURL = cli
        // Codex 从已核对的 CODEX_HOME 查找并复用共享后台。
        task.arguments = ["queue","--disable","daemon_auto_start",
                          "--thread",thread.uuidString.lowercased(),"--message="+text]
        task.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        // 投递只使用已核对的本机存储，避免继承启动终端的远程路由。
        task.environment = ["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin",
                            "CODEX_HOME":store.path,"TMPDIR":NSTemporaryDirectory()]

        task.standardInput = FileHandle.nullDevice
        task.standardError = output
        task.standardOutput = output
        try task.run()
        let timeout = DispatchWorkItem {
            if task.isRunning {kill(task.processIdentifier,SIGKILL)}
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+12,execute:timeout)
        DispatchQueue.global(qos:.userInitiated).async {
            var data = Data()
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty {break}
                data.append(chunk.suffix(8192))
                if data.count > 8192 {data.removeFirst(data.count-8192)}
            }
            task.waitUntilExit()
            let lines = String(decoding:data,as:UTF8.self).split(whereSeparator:\.isNewline)
            let status = task.terminationStatus
            // CLI 向 stderr 输出警告，成功回执独占一行，须同时匹配队列项和原会话。
            let ids = lines.compactMap {receipt(Data($0.utf8),thread:thread)}
            let errorLine = lines.last {$0.hasPrefix("Error: ") || $0.hasPrefix("error: ")}
            let result:Result<UUID,SubmissionError>
            if status == 0,ids.count == 1 {
                result = .success(ids[0])
            } else if status != 0,task.terminationReason == .exit,
                      errorLine?.dropFirst("Error: ".count).hasPrefix("cannot queue through an embedded app server while a local app-server daemon is running") == true {
                result = .failure(.sharedDaemonRequired)
            } else {
                let reason:String
                if task.terminationReason == .uncaughtSignal {reason = L10n.format(.conversation,"desktopQueue.submit.text",String(describing:status))}
                else if status == 0 {reason = L10n.text(.conversation,"desktopQueue.submit.text.2")}
                else if let errorLine {
                    reason = String(errorLine.prefix(320))
                } else {reason = L10n.format(.conversation,"desktopQueue.submit.text.3",String(describing:status))}
                result = .failure(.unconfirmed(reason))
            }
            DispatchQueue.main.async {timeout.cancel(); completion(result)}
        }
        return task
    }
}
