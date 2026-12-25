import SwiftUI
import AntigravityRemoteShared

@MainActor
func unavailableReason(
    for conversation: ConversationSummary,
    store: ApprovalStore,
    includeConnectionWarning: Bool = true
) -> String? {
        guard store.canAttemptSend else { return "请先选择并配对电脑" }
        if !store.isEffectivelyConnected {
            return includeConnectionWarning ? "实时连接未就绪 · 仍可尝试发送，失败保留草稿" : nil
        }
        switch conversation.effectiveProvider {
        case .codex:
            if !store.codexAvailable { return "尚未检测到 Codex CLI · 可尝试发送并核实结果" }
            if conversation.codexDesktop == true && store.codexDesktopAvailable == false {
                return "尚未检测到桌面连接 · 可尝试发送，失败不会自动切换 CLI"
            }
        case .deepseek:
            if !store.deepseekAvailable { return "尚未检测到 DeepSeek CLI · 可尝试发送或检查电脑端" }
        case .claude:
            if !store.claudeAvailable { return "尚未检测到 Claude Code CLI · 仍可尝试发送" }
        case .antigravity: break
        }
        return nil
    }


enum ProviderFilter: String, CaseIterable, Identifiable {
    case all
    case antigravity
    case codex
    case claude
    case deepseek

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .antigravity: "AGY"
        case .codex: "Codex"
        case .claude: "Claude"
        case .deepseek: "DeepSeek"
        }
    }
}

enum SessionTarget: String, CaseIterable, Identifiable {
    case desktop
    case cli

    var id: String { rawValue }
    var label: String {
        switch self {
        case .desktop: "桌面端"
        case .cli: "CLI"
        }
    }
}

enum ModelPreferenceStore {
    private static let convPrefix = "agy.selectedModel.conv."
    private static let providerPrefix = "agy.selectedModel.provider."

    static func model(forConversation id: String) -> String {
        UserDefaults.standard.string(forKey: convPrefix + id) ?? ""
    }

    static func setModel(_ model: String, forConversation id: String) {
        if model.isEmpty {
            UserDefaults.standard.removeObject(forKey: convPrefix + id)
        } else {
            UserDefaults.standard.set(model, forKey: convPrefix + id)
        }
    }

    static func lastModel(forProvider provider: AgentProvider) -> String {
        UserDefaults.standard.string(forKey: providerPrefix + provider.rawValue) ?? ""
    }

    static func setLastModel(_ model: String, forProvider provider: AgentProvider) {
        if model.isEmpty {
            UserDefaults.standard.removeObject(forKey: providerPrefix + provider.rawValue)
        } else {
            UserDefaults.standard.set(model, forKey: providerPrefix + provider.rawValue)
        }
    }
}

struct ModelEffortVariant: Identifiable, Hashable {
    let effort: String
    let option: ModelOption
    var id: String { option.id }
}

struct ModelFamilyGroup: Identifiable, Hashable {
    let name: String
    let variants: [ModelEffortVariant]
    var id: String { name }

    var hasMultipleEfforts: Bool { variants.count > 1 }

    func preferredOption(matchingEffort preferredEffort: String?) -> ModelOption {
        if let preferredEffort,
           let match = variants.first(where: { $0.effort.caseInsensitiveCompare(preferredEffort) == .orderedSame }) {
            return match.option
        }
        if let high = variants.first(where: { $0.effort.caseInsensitiveCompare("High") == .orderedSame }) {
            return high.option
        }
        if let med = variants.first(where: { $0.effort.caseInsensitiveCompare("Medium") == .orderedSame }) {
            return med.option
        }
        return variants[0].option
    }
}

func groupModelFamilies(_ options: [ModelOption]) -> [ModelFamilyGroup] {
    let levels = ["Light", "Low", "Medium", "High", "XHigh", "Max", "Ultra", "Persistent"]
    let effortOrder = Dictionary(uniqueKeysWithValues: (levels + levels.map { $0 + " · Fast" }).enumerated().map { ($1, $0) })
    let knownEfforts = Set(effortOrder.keys.map { $0.lowercased() })
    var order: [String] = []
    var buckets: [String: [ModelEffortVariant]] = [:]

    for opt in options {
        var baseName = opt.label
        var effort = ""
        if opt.label.hasSuffix(")"),
           let openIdx = opt.label.lastIndex(of: "(") {
            let inside = String(opt.label[opt.label.index(after: openIdx)..<opt.label.index(before: opt.label.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            if knownEfforts.contains(inside.lowercased()) {
                baseName = String(opt.label[..<openIdx]).trimmingCharacters(in: .whitespaces)
                effort = inside
            }
        }
        if buckets[baseName] == nil { order.append(baseName) }
        buckets[baseName, default: []].append(ModelEffortVariant(effort: effort, option: opt))
    }

    return order.compactMap { name in
        guard let list = buckets[name], !list.isEmpty else { return nil }
        let sorted = list.sorted { a, b in
            (effortOrder[a.effort] ?? 99) < (effortOrder[b.effort] ?? 99)
        }
        return ModelFamilyGroup(name: name, variants: sorted)
    }
}

func resolveModelSelection(id: String, in families: [ModelFamilyGroup]) -> (family: ModelFamilyGroup, variant: ModelEffortVariant)? {
    guard !id.isEmpty else { return nil }
    for family in families {
        if let variant = family.variants.first(where: { $0.option.id == id }) {
            return (family, variant)
        }
    }
    return nil
}

func formattedModelDisplayName(id: String, options: [ModelOption]) -> String {
    if id.isEmpty { return "选择模型" }
    let families = groupModelFamilies(options)
    if let resolved = resolveModelSelection(id: id, in: families) {
        if resolved.family.hasMultipleEfforts && !resolved.variant.effort.isEmpty {
            return "\(resolved.family.name) · \(resolved.variant.effort)"
        }
        return resolved.family.name
    }
    return options.first(where: { $0.id == id })?.label ?? id
}

private let monthDayDashFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd"
    return formatter
}()

func compactRelativeTime(_ date: Date) -> String {
    let seconds = max(0, Int(Date().timeIntervalSince(date)))
    if seconds < 60 { return "刚刚" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)分钟前" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)小时前" }
    let days = hours / 24
    if days < 7 { return "\(days)天前" }
    return monthDayDashFormatter.string(from: date)
}

func decodeIdSet(_ raw: String) -> Set<String> {
    Set(raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
}

func encodeIdSet(_ set: Set<String>) -> String {
    set.sorted().joined(separator: "\n")
}

