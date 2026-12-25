import Foundation

/// 已经筛选且去除置顶项的会话按桌面项目归组。缺少项目元数据时兼容旧版目录分组。
public struct ConversationGroup: Identifiable, Equatable, Sendable {
    public static let recentID = "__recent__"
    public static let otherID = "__ungrouped__"

    public let id: String
    public let name: String
    public let conversations: [ConversationSummary]
    public let hasRunning: Bool
    public let pendingApprovalCount: Int

    private var priority: Int {
        switch id {
        case Self.recentID: 0
        case Self.otherID: 1
        default: 2
        }
    }

    private init(id: String, rows: [ConversationSummary]) {
        self.id = id
        let sorted = rows.sorted {
            $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.id < $1.id
        }
        conversations = sorted
        name = sorted.first?.groupDisplayName ?? id
        hasRunning = rows.contains { $0.runState == .running }
        pendingApprovalCount = rows.reduce(0) { $0 + $1.pendingApprovalCount }
    }

    /// 兼容原来按目录保存的折叠状态。只迁移已经收到明确项目归属的目录。
    public static func migratedCollapsedIDs(_ saved: Set<String>, rows: [ConversationSummary]) -> Set<String> {
        var result = saved
        if result.remove("codex-project:") != nil { result.insert(recentID) }
        for row in rows where row.effectiveProvider == .antigravity && row.cliLabel == nil && row.desktopProjectId?.isEmpty == false {
            let path = row.directory
            if !path.isEmpty && saved.contains(path) {
                result.remove(path)
                result.insert(row.groupID)
            }
        }
        return result
    }

    public static func grouped(_ rows: [ConversationSummary]) -> [Self] {
        Dictionary(grouping: rows, by: \.groupID).map { Self(id: $0.key, rows: $0.value) }
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
                let left = lhs.conversations.first?.updatedAt ?? .distantPast
                let right = rhs.conversations.first?.updatedAt ?? .distantPast
                return left != right ? left > right : lhs.id < rhs.id
            }
    }
}

extension ConversationSummary {
    fileprivate var directory: String {
        projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // Keep legacy summaries with unknown origins in their original project.
    fileprivate var cliLabel: String? {
        switch effectiveProvider {
        case .antigravity: agySource == "cli" ? "Antigravity CLI" : nil
        case .codex: codexDesktop == false ? "Codex CLI" : nil
        case .claude: "Claude Code CLI"
        case .deepseek: "DeepSeek CLI"
        }
    }

    fileprivate var groupID: String {
        if cliLabel != nil {
            return "\(effectiveProvider.rawValue)-cli:" + directory
        }
        if let id = desktopProjectId {
            return id.isEmpty ? ConversationGroup.recentID : "\(effectiveProvider.rawValue)-project:\(id)"
        }
        return directory.isEmpty ? ConversationGroup.otherID : directory
    }

    /// 只转换展示名称，向主机发送请求时仍保留原始路径。
    public static func folderLabel(_ path: String) -> String {
        let windows = path.hasPrefix("\\\\") || path.dropFirst().hasPrefix(":\\")
        let normalized = windows ? path.replacingOccurrences(of: "\\", with: "/") : path
        return normalized.split(separator: "/").last.map(String.init) ?? path
    }

    public var groupDisplayName: String {
        if let cliLabel {
            guard !directory.isEmpty else { return cliLabel }
            let suffix = effectiveProvider == .antigravity ? "CLI" : cliLabel
            return Self.folderLabel(directory) + " · " + suffix
        }
        switch groupID {
        case ConversationGroup.recentID: return "最近"
        case ConversationGroup.otherID: return "其他会话"
        default:
            if let name = desktopProjectName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            if !directory.isEmpty { return Self.folderLabel(directory) }
            return "项目 " + String((desktopProjectId ?? "").prefix(8))
        }
    }
}
