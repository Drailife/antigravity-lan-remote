/// 仅控制这台电脑在客户端的展示与新建默认值，保留所有会话。
public struct AgentPreferences: Codable, Hashable, Sendable {
    public var hidden: Set<AgentProvider> = []
    public var preferred: AgentProvider = .antigravity
    public var cli: Set<AgentProvider> = []

    public init() {}

    public var enabled: [AgentProvider] {
        let visible = AgentProvider.allCases.filter { !hidden.contains($0) }
        return visible.isEmpty ? AgentProvider.allCases : visible
    }

    public var defaultProvider: AgentProvider {
        enabled.contains(preferred) ? preferred : enabled[0]
    }

    public mutating func setEnabled(_ value: Bool, for provider: AgentProvider) {
        var visible = Set(enabled)
        if value { visible.insert(provider) } else { visible.remove(provider) }
        guard !visible.isEmpty else { return }
        hidden = Set(AgentProvider.allCases).subtracting(visible)
        preferred = defaultProvider
    }
}
