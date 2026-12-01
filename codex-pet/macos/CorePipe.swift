import Foundation
import Darwin

typealias PetCoreFrame = [String: Any]

final class CorePipe {
    let id = UUID()
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()

    init(_ executable: URL, _ arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
    }

    func run(receive: @escaping (PetCoreFrame) -> Void, ended: @escaping (String) -> Void) throws {
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw NSError(domain:NSPOSIXErrorDomain,code:Int(errno))
        }
        try process.run()
        let stream = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            var bytes = [UInt8](repeating: 0, count: 16_384)
            var reason = "核心连接已关闭"
            do {
                while true {
                    let count = bytes.withUnsafeMutableBytes { Darwin.read(stream.fileDescriptor, $0.baseAddress, $0.count) }
                    if count == 0 { break }
                    if count < 0 {
                        if errno == EINTR { continue }
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    pending.append(contentsOf: bytes.prefix(count))
                    while let nl = pending.firstIndex(of: 10) {
                        let data = pending[..<nl]
                        let object = try JSONSerialization.jsonObject(with: data)
                        guard let frame = object as? PetCoreFrame else { throw CocoaError(.coderInvalidValue) }
                        DispatchQueue.main.async { receive(frame) }
                        pending.removeSubrange(...nl)
                    }
                }
            } catch { reason = error.localizedDescription }
            let message = reason
            DispatchQueue.main.async { ended(message) }
        }
    }

    func send(_ frame: PetCoreFrame) throws {
        var data = try JSONSerialization.data(withJSONObject: frame)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }
    func close() { try? input.fileHandleForWriting.close() }
}
