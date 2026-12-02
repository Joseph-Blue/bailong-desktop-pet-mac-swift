import Foundation
import Darwin

struct WorkspaceReadFailure: LocalizedError, Equatable {
    let diagnostic: String
    let permissionMessage: String?
    var errorDescription: String? { permissionMessage ?? diagnostic }

    init(_ error: Error, directory: String) {
        diagnostic = error.localizedDescription
        permissionMessage = Self.permissionMessage(for: URL(fileURLWithPath: directory))
    }

    // 只在读取失败后检查目标目录。Git 退出码 128 也用于引用、配置等错误。
    static func permissionMessage(for project: URL) -> String? {
        let manager = FileManager.default
        let locations: [(FileManager.SearchPathDirectory, String)] = [
            (.documentDirectory, "workspace.access.documents"),
            (.desktopDirectory, "workspace.access.desktop"),
            (.downloadsDirectory, "workspace.access.downloads")
        ]
        let path = project.standardizedFileURL.path
        guard let location = locations.first(where: { directory, _ in
            guard let root = manager.urls(for: directory, in: .userDomainMask).first?.standardizedFileURL.path else { return false }
            return path == root || path.hasPrefix(root + "/")
        }) else { return nil }

        let code: Int32
        if let stream = opendir(path) {
            defer { closedir(stream) }
            errno = 0
            guard readdir(stream) == nil else { return nil }
            code = errno
        } else {
            code = errno
        }
        guard code == EPERM || code == EACCES else { return nil }
        return L10n.format(.workspace, "workspace.access.denied", L10n.text(.workspace, location.1))
    }
}
