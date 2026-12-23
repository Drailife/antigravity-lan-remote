import Foundation

public struct CodexProject: Decodable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let roots: [String]

    /// 保留所有最长匹配，多个项目共享文件夹时由用户选择。
    public static func matching(_ projects: [Self], cwd: String) -> [Self] {
        let path = key(cwd.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !path.isEmpty else { return [] }
        var best = 0
        var result = [Self]()
        for project in projects {
            let length = project.roots.map(key)
                .filter { !$0.isEmpty && (path == $0 || path.hasPrefix($0 == "/" ? "/" : $0 + "/")) }
                .map { $0.utf16.count }.max() ?? 0
            guard length > 0, length >= best else { continue }
            if length > best {
                best = length
                result.removeAll()
            }
            result.append(project)
        }
        return result
    }

    private static func key(_ raw: String) -> String {
        var path = raw.hasPrefix("\\\\?\\") ? String(raw.dropFirst(4)) : raw
        if path.dropFirst().hasPrefix(":") || path.hasPrefix("\\\\") || path.hasPrefix("//") {
            path = path.replacingOccurrences(of: "\\", with: "/").lowercased()
        }
        while path.count > 1 && path.last == "/" { path.removeLast() }
        return path
    }
}
