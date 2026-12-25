import Foundation

public enum RemoteMode: String, Codable, Sendable, Equatable, CaseIterable {
    case remote
    case desk
}

public enum RiskLevel: String, Codable, Sendable, Equatable, CaseIterable {
    case low
    case medium
    case high
}

public enum ApprovalStatus: String, Codable, Sendable, Equatable {
    case pending
    case approved
    case denied
    case deferredToMac = "deferred_to_mac"
    case expired
}

public enum ApprovalDecision: String, Codable, Sendable, Equatable {
    case allow
    case deny
    case ask
}

public enum ApprovalDecisionOutcome: Sendable, Equatable {
    /// The server accepted this submission.
    case applied
    /// A confirmed terminal decision matches the requested decision.
    case alreadyApplied
    /// The approval ended with a different or unconfirmed decision. Expiration also uses this outcome.
    case conflict(status: ApprovalStatus?, decision: ApprovalDecision?)
    case failed
}

public enum ConversationRunState: String, Codable, Sendable, Equatable {
    case idle
    case running
    case cancelling
    case waitingApproval = "waiting_approval"
}

public enum TranscriptRole: String, Codable, Sendable, Equatable {
    case user
    case assistant
    case tool
    case system
}

public enum TranscriptKind: String, Codable, Sendable, Equatable {
    case text
    case toolCall = "tool_call"
    case toolResult = "tool_result"
    case error
    case status
}

public struct ApprovalRequest: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var conversationId: String
    public var conversationTitle: String?
    public var stepIdx: Int?
    public var toolName: String
    public var riskLevel: RiskLevel
    public var summary: String
    public var redactedPreview: String
    public var cwd: String?
    public var args: [String: JSONValue]
    public var status: ApprovalStatus
    public var createdAt: Date
    public var expiresAt: Date
    public var resolvedAt: Date?
    public var resolvedBy: String?
    public var decision: ApprovalDecision?

    public init(
        id: String,
        conversationId: String,
        conversationTitle: String? = nil,
        stepIdx: Int? = nil,
        toolName: String,
        riskLevel: RiskLevel,
        summary: String,
        redactedPreview: String,
        cwd: String? = nil,
        args: [String: JSONValue],
        status: ApprovalStatus,
        createdAt: Date,
        expiresAt: Date,
        resolvedAt: Date? = nil,
        resolvedBy: String? = nil,
        decision: ApprovalDecision? = nil
    ) {
        self.id = id
        self.conversationId = conversationId
        self.conversationTitle = conversationTitle
        self.stepIdx = stepIdx
        self.toolName = toolName
        self.riskLevel = riskLevel
        self.summary = summary
        self.redactedPreview = redactedPreview
        self.cwd = cwd
        self.args = args
        self.status = status
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.resolvedAt = resolvedAt
        self.resolvedBy = resolvedBy
        self.decision = decision
    }
}

public struct ApprovalResolvedPayload: Codable, Sendable, Equatable {
    public var id: String
    public var status: ApprovalStatus
    public var decision: ApprovalDecision?
    public var resolvedBy: String?
    public var resolvedAt: Date?

    public init(
        id: String,
        status: ApprovalStatus,
        decision: ApprovalDecision? = nil,
        resolvedBy: String? = nil,
        resolvedAt: Date? = nil
    ) {
        self.id = id
        self.status = status
        self.decision = decision
        self.resolvedBy = resolvedBy
        self.resolvedAt = resolvedAt
    }
}

public enum AgentProvider: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case antigravity
    case codex
    case deepseek
    case claude

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = AgentProvider(rawValue: raw) ?? .antigravity
    }
}

public enum FollowupMode: String, Sendable, Hashable {
    case steer, restart, takeover, append
}

public struct ConversationSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var provider: AgentProvider?
    public var effectiveProvider: AgentProvider { provider ?? .antigravity }
    public var title: String
    public var projectPath: String?
    public var codexDesktop: Bool?
    public var codexTurnId: String?
    public var desktopTurn: String? {
        guard followupMode == .steer, let codexTurnId, !codexTurnId.isEmpty else { return nil }
        return codexTurnId
    }
    public var agySource: String?
    public var agyStopMode: String?
    public var followupMode: FollowupMode? {
        guard runState == .running || runState == .waitingApproval else { return nil }
        switch effectiveProvider {
        case .codex: return codexDesktop == true ? .steer : .restart
        case .antigravity:
            if agyStopMode == "process" { return .restart }
            if agyStopMode == "request" { return .append }
            return nil
        case .deepseek, .claude: return .restart
        }
    }

    public var canStopTask: Bool {
        if effectiveProvider == .codex && codexDesktop == true { return desktopTurn != nil }
        if effectiveProvider != .antigravity { return runState == .running }
        return (runState == .running || runState == .waitingApproval)
            && (agyStopMode == "request" || agyStopMode == "process")
    }
    public var desktopProjectId: String?
    public var desktopProjectName: String?
    public var runState: ConversationRunState
    public var pendingApprovalCount: Int
    public var lastMessagePreview: String?
    public var updatedAt: Date

    public init(
        id: String,
        title: String,
        projectPath: String? = nil,
        runState: ConversationRunState,
        pendingApprovalCount: Int,
        lastMessagePreview: String? = nil,
        updatedAt: Date,
        provider: AgentProvider? = nil
    ) {
        self.id = id
        self.provider = provider
        self.title = title
        self.projectPath = projectPath
        self.runState = runState
        self.pendingApprovalCount = pendingApprovalCount
        self.lastMessagePreview = lastMessagePreview
        self.updatedAt = updatedAt
    }
}

public struct TranscriptImage: Codable, Sendable, Equatable, Identifiable {
    public var id: String { path }
    public var path: String
    public var mimeType: String?

    public init(path: String, mimeType: String? = nil) {
        self.path = path
        self.mimeType = mimeType
    }
}

public struct TranscriptItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var conversationId: String
    public var role: TranscriptRole
    public var kind: TranscriptKind
    public var text: String
    public var toolName: String?
    public var toolStatus: String?
    public var images: [TranscriptImage]?
    public var timestamp: Date
    public var codexTurnId: String?
    public var forkTurnId: String?

    public init(
        id: String,
        conversationId: String,
        role: TranscriptRole,
        kind: TranscriptKind,
        text: String,
        toolName: String? = nil,
        toolStatus: String? = nil,
        images: [TranscriptImage]? = nil,
        timestamp: Date
    ) {
        self.id = id
        self.conversationId = conversationId
        self.role = role
        self.kind = kind
        self.text = text
        self.toolName = toolName
        self.toolStatus = toolStatus
        self.images = images
        self.timestamp = timestamp
    }
}

public struct RemoteQuestion: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var conversationId: String?
    public var question: String
    public var options: [String]
    public var allowFreeText: Bool
    public var status: String
    public var createdAt: Date
    public var expiresAt: Date

    public init(
        id: String,
        conversationId: String? = nil,
        question: String,
        options: [String],
        allowFreeText: Bool,
        status: String,
        createdAt: Date,
        expiresAt: Date
    ) {
        self.id = id
        self.conversationId = conversationId
        self.question = question
        self.options = options
        self.allowFreeText = allowFreeText
        self.status = status
        self.createdAt = createdAt
        self.expiresAt = expiresAt
    }
}

public struct QuestionAnsweredPayload: Codable, Sendable, Equatable {
    public var id: String
    public var status: String
    public var selectedOption: String?
    public var freeText: String?

    public init(
        id: String,
        status: String,
        selectedOption: String? = nil,
        freeText: String? = nil
    ) {
        self.id = id
        self.status = status
        self.selectedOption = selectedOption
        self.freeText = freeText
    }
}

public struct TaskStoppedPayload: Codable, Sendable, Equatable {
    public var conversationId: String
    public var title: String?
    public var terminationReason: String?
    public var error: String?
    public var summary: String?

    public init(
        conversationId: String,
        title: String? = nil,
        terminationReason: String? = nil,
        error: String? = nil,
        summary: String? = nil
    ) {
        self.conversationId = conversationId
        self.title = title
        self.terminationReason = terminationReason
        self.error = error
        self.summary = summary
    }
}

public struct DeviceInfo: Codable, Sendable, Equatable, Identifiable {
    public var id: String { deviceId }
    public var deviceId: String
    public var deviceName: String
    public var deviceType: String
    public var online: Bool
    public var createdAt: Date?
    public var lastSeenAt: Date?

    public init(
        deviceId: String,
        deviceName: String,
        deviceType: String,
        online: Bool,
        createdAt: Date? = nil,
        lastSeenAt: Date? = nil
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceType = deviceType
        self.online = online
        self.createdAt = createdAt
        self.lastSeenAt = lastSeenAt
    }
}

public struct BridgeHealth: Codable, Sendable, Equatable {
    public var bridgeId: String
    public var hostName: String
    public var protocolVersion: Int
    public var remoteMode: RemoteMode
    public var pairingActive: Bool
    public var tlsEnabled: Bool?
    public var tlsFingerprint: String?

    public init(
        bridgeId: String,
        hostName: String,
        protocolVersion: Int,
        remoteMode: RemoteMode,
        pairingActive: Bool,
        tlsEnabled: Bool? = nil,
        tlsFingerprint: String? = nil
    ) {
        self.bridgeId = bridgeId
        self.hostName = hostName
        self.protocolVersion = protocolVersion
        self.remoteMode = remoteMode
        self.pairingActive = pairingActive
        self.tlsEnabled = tlsEnabled
        self.tlsFingerprint = tlsFingerprint
    }
}

public enum ClaudePermissionMode: String, CaseIterable, Identifiable, Sendable, Hashable {
    case acceptEdits
    case `default`
    case plan
    case dontAsk

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .acceptEdits: "自动编辑"
        case .default: "逐条确认"
        case .plan: "规划模式"
        case .dontAsk: "静默放行"
        }
    }

    public var detailLabel: String {
        switch self {
        case .acceptEdits: "自动允许文件编辑（推荐）"
        case .default: "每次敏感操作均询问"
        case .plan: "仅分析规划，不直接修改"
        case .dontAsk: "不询问直接放行"
        }
    }
}

public struct BridgeStatus: Codable, Sendable, Equatable {
    public var mode: RemoteMode
    public var hostName: String
    public var bridgeId: String
    public var onlineDeviceCount: Int
    public var pendingApprovalCount: Int
    public var activeConversationCount: Int
    public var codexAvailable: Bool?
    public var codexDesktopAvailable: Bool?
    public var deepseekAvailable: Bool?
    public var claudeAvailable: Bool?
    public var hostTurboMode: Bool?

    public init(
        mode: RemoteMode,
        hostName: String,
        bridgeId: String,
        onlineDeviceCount: Int,
        pendingApprovalCount: Int,
        activeConversationCount: Int,
        codexAvailable: Bool? = nil,
        deepseekAvailable: Bool? = nil,
        claudeAvailable: Bool? = nil,
        hostTurboMode: Bool? = nil
    ) {
        self.mode = mode
        self.hostName = hostName
        self.bridgeId = bridgeId
        self.onlineDeviceCount = onlineDeviceCount
        self.pendingApprovalCount = pendingApprovalCount
        self.activeConversationCount = activeConversationCount
        self.codexAvailable = codexAvailable
        self.deepseekAvailable = deepseekAvailable
        self.claudeAvailable = claudeAvailable
        self.hostTurboMode = hostTurboMode
    }
}

public struct ProjectRuleOverride: Codable, Sendable, Equatable {
    public var autoAllowReadOnly: Bool?
    public var respectHostTurboMode: Bool?
    public var autoApproveSafe: Bool?
    public var readOnlyTools: [String]?
    public var allowCommandPatterns: [String]?
    public var denyCommandPatterns: [String]?
    public var highRiskPatterns: [String]?

    public init(
        autoAllowReadOnly: Bool? = nil,
        respectHostTurboMode: Bool? = nil,
        autoApproveSafe: Bool? = nil,
        readOnlyTools: [String]? = nil,
        allowCommandPatterns: [String]? = nil,
        denyCommandPatterns: [String]? = nil,
        highRiskPatterns: [String]? = nil
    ) {
        self.autoAllowReadOnly = autoAllowReadOnly
        self.respectHostTurboMode = respectHostTurboMode
        self.autoApproveSafe = autoApproveSafe
        self.readOnlyTools = readOnlyTools
        self.allowCommandPatterns = allowCommandPatterns
        self.denyCommandPatterns = denyCommandPatterns
        self.highRiskPatterns = highRiskPatterns
    }
}

/// Only non-nil top-level rules are included in the update.
public struct ApprovalRulesPatch: Encodable, Sendable {
    public var autoAllowReadOnly: Bool?
    public var respectHostTurboMode: Bool?
    public var autoApproveSafe: Bool?
    public var readOnlyTools: [String]?
    public var allowCommandPatterns: [String]?
    public var denyCommandPatterns: [String]?
    public var highRiskPatterns: [String]?

    public init(
        autoAllowReadOnly: Bool? = nil,
        respectHostTurboMode: Bool? = nil,
        autoApproveSafe: Bool? = nil,
        readOnlyTools: [String]? = nil,
        allowCommandPatterns: [String]? = nil,
        denyCommandPatterns: [String]? = nil,
        highRiskPatterns: [String]? = nil
    ) {
        self.autoAllowReadOnly = autoAllowReadOnly
        self.respectHostTurboMode = respectHostTurboMode
        self.autoApproveSafe = autoApproveSafe
        self.readOnlyTools = readOnlyTools
        self.allowCommandPatterns = allowCommandPatterns
        self.denyCommandPatterns = denyCommandPatterns
        self.highRiskPatterns = highRiskPatterns
    }
}

public struct ApprovalRules: Codable, Sendable, Equatable {
    public var autoAllowReadOnly: Bool
    public var respectHostTurboMode: Bool
    public var autoApproveSafe: Bool
    public var readOnlyTools: [String]
    public var allowCommandPatterns: [String]
    public var denyCommandPatterns: [String]
    public var highRiskPatterns: [String]
    public var projectOverrides: [String: ProjectRuleOverride]

    public init(
        autoAllowReadOnly: Bool,
        respectHostTurboMode: Bool = true,
        autoApproveSafe: Bool = false,
        readOnlyTools: [String],
        allowCommandPatterns: [String],
        denyCommandPatterns: [String],
        highRiskPatterns: [String],
        projectOverrides: [String: ProjectRuleOverride]
    ) {
        self.autoAllowReadOnly = autoAllowReadOnly
        self.respectHostTurboMode = respectHostTurboMode
        self.autoApproveSafe = autoApproveSafe
        self.readOnlyTools = readOnlyTools
        self.allowCommandPatterns = allowCommandPatterns
        self.denyCommandPatterns = denyCommandPatterns
        self.highRiskPatterns = highRiskPatterns
        self.projectOverrides = projectOverrides
    }

    private enum CodingKeys: String, CodingKey {
        case autoAllowReadOnly
        case respectHostTurboMode
        case autoApproveSafe
        case readOnlyTools
        case allowCommandPatterns
        case denyCommandPatterns
        case highRiskPatterns
        case projectOverrides
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoAllowReadOnly = try container.decode(Bool.self, forKey: .autoAllowReadOnly)
        respectHostTurboMode = try container.decodeIfPresent(Bool.self, forKey: .respectHostTurboMode) ?? true
        autoApproveSafe = try container.decodeIfPresent(Bool.self, forKey: .autoApproveSafe) ?? false
        readOnlyTools = try container.decode([String].self, forKey: .readOnlyTools)
        allowCommandPatterns = try container.decode([String].self, forKey: .allowCommandPatterns)
        denyCommandPatterns = try container.decode([String].self, forKey: .denyCommandPatterns)
        highRiskPatterns = try container.decode([String].self, forKey: .highRiskPatterns)
        projectOverrides = try container.decode([String: ProjectRuleOverride].self, forKey: .projectOverrides)
    }
}

public struct BarkNotificationConfig: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var serverUrl: String
    public var deviceKey: String
    public var group: String
    public var sound: String
    public var notifyOnApproval: Bool
    public var notifyOnTaskStopped: Bool
    public var notifyOnQuestion: Bool
    public var notifyOnError: Bool

    public init(
        enabled: Bool,
        serverUrl: String,
        deviceKey: String,
        group: String,
        sound: String,
        notifyOnApproval: Bool,
        notifyOnTaskStopped: Bool,
        notifyOnQuestion: Bool,
        notifyOnError: Bool
    ) {
        self.enabled = enabled
        self.serverUrl = serverUrl
        self.deviceKey = deviceKey
        self.group = group
        self.sound = sound
        self.notifyOnApproval = notifyOnApproval
        self.notifyOnTaskStopped = notifyOnTaskStopped
        self.notifyOnQuestion = notifyOnQuestion
        self.notifyOnError = notifyOnError
    }
}

public struct NotificationSettings: Codable, Sendable, Equatable {
    public var bark: BarkNotificationConfig

    public init(bark: BarkNotificationConfig) {
        self.bark = bark
    }
}

public struct NotificationTestResult: Codable, Sendable, Equatable {
    public var ok: Bool
    public var error: String?

    public init(ok: Bool, error: String?) {
        self.ok = ok
        self.error = error
    }
}

public struct PairingResponse: Codable, Sendable, Equatable {
    public var deviceId: String
    public var deviceToken: String
    public var bridgeId: String
    public var hostName: String

    public init(
        deviceId: String,
        deviceToken: String,
        bridgeId: String,
        hostName: String
    ) {
        self.deviceId = deviceId
        self.deviceToken = deviceToken
        self.bridgeId = bridgeId
        self.hostName = hostName
    }
}

public struct BridgeErrorDetail: Codable, Sendable, Equatable {
    public var code: String
    public var message: String

    public init(
        code: String,
        message: String
    ) {
        self.code = code
        self.message = message
    }
}

public struct BridgeErrorEnvelope: Codable, Sendable, Equatable {
    public var error: BridgeErrorDetail

    public init(
        error: BridgeErrorDetail
    ) {
        self.error = error
    }
}

public struct RemoteEndpoint: Codable, Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var tlsFingerprint: String?

    public init(host: String, port: Int = 443, tlsFingerprint: String? = nil) {
        self.host = host
        self.port = port
        self.tlsFingerprint = tlsFingerprint
    }
}

public enum ConnectionPreference: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case auto
    case lanOnly
    case remoteFirst
    case remoteOnly
}

public struct BridgeEndpoint: Sendable, Equatable, Hashable {
    public var host: String
    public var port: Int
    public var useTLS: Bool
    public var tlsFingerprint: String?
    public var isRemote: Bool

    public init(host: String, port: Int, useTLS: Bool, tlsFingerprint: String? = nil, isRemote: Bool = false) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.tlsFingerprint = tlsFingerprint
        self.isRemote = isRemote
    }
}

public struct HostProfile: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var hostName: String
    public var lanHost: String
    public var tailscaleHost: String?
    public var port: Int
    public var deviceId: String
    public var deviceToken: String
    public var useTLS: Bool
    public var tlsFingerprint: String?
    public var lastConnectedAt: Date?
    public var remoteEndpoint: RemoteEndpoint?
    public var connectionPreference: ConnectionPreference?
    public var customName: String?
    public var agentPreferences: AgentPreferences?

    public var effectiveConnectionPreference: ConnectionPreference { connectionPreference ?? .auto }

    public var displayName: String {
        if let custom = customName?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return lanHost }
        return trimmed.hasSuffix(".local") ? String(trimmed.dropLast(6)) : trimmed
    }

    public init(
        id: String,
        hostName: String,
        lanHost: String,
        tailscaleHost: String? = nil,
        port: Int,
        deviceId: String,
        deviceToken: String,
        useTLS: Bool,
        tlsFingerprint: String? = nil,
        lastConnectedAt: Date? = nil,
        remoteEndpoint: RemoteEndpoint? = nil,
        connectionPreference: ConnectionPreference? = nil,
        customName: String? = nil
    ) {
        self.id = id
        self.hostName = hostName
        self.lanHost = lanHost
        self.tailscaleHost = tailscaleHost
        self.port = port
        self.deviceId = deviceId
        self.deviceToken = deviceToken
        self.useTLS = useTLS
        self.tlsFingerprint = tlsFingerprint
        self.lastConnectedAt = lastConnectedAt
        self.remoteEndpoint = remoteEndpoint
        self.connectionPreference = connectionPreference
        self.customName = customName
    }
}

public struct PairingURI: Sendable, Equatable {
    public var host: String
    public var port: Int
    public var code: String
    public var fingerprint: String
    public var tlsFingerprint: String?

    public init(
        host: String,
        port: Int,
        code: String,
        fingerprint: String,
        tlsFingerprint: String? = nil
    ) {
        self.host = host
        self.port = port
        self.code = code
        self.fingerprint = fingerprint
        self.tlsFingerprint = tlsFingerprint
    }
}

public struct SnapshotPayload: Codable, Sendable, Equatable {
    public var mode: RemoteMode
    public var hostName: String
    public var pendingApprovals: [ApprovalRequest]
    public var pendingQuestions: [RemoteQuestion]?
    public var conversations: [ConversationSummary]
    public var connectedDevices: [DeviceInfo]?

    public init(
        mode: RemoteMode,
        hostName: String,
        pendingApprovals: [ApprovalRequest],
        pendingQuestions: [RemoteQuestion]? = nil,
        conversations: [ConversationSummary],
        connectedDevices: [DeviceInfo]? = nil
    ) {
        self.mode = mode
        self.hostName = hostName
        self.pendingApprovals = pendingApprovals
        self.pendingQuestions = pendingQuestions
        self.conversations = conversations
        self.connectedDevices = connectedDevices
    }
}

public struct TranscriptDeltaPayload: Codable, Sendable, Equatable {
    public var conversationId: String
    public var items: [TranscriptItem]

    public init(
        conversationId: String,
        items: [TranscriptItem]
    ) {
        self.conversationId = conversationId
        self.items = items
    }
}

public struct ComplicationSnapshot: Codable, Sendable, Equatable {
    public var hostName: String
    public var mode: RemoteMode
    public var pendingApprovalCount: Int
    public var runningConversationCount: Int
    public var topApprovalSummary: String?
    public var updatedAt: Date

    public init(
        hostName: String,
        mode: RemoteMode,
        pendingApprovalCount: Int,
        runningConversationCount: Int,
        topApprovalSummary: String? = nil,
        updatedAt: Date
    ) {
        self.hostName = hostName
        self.mode = mode
        self.pendingApprovalCount = pendingApprovalCount
        self.runningConversationCount = runningConversationCount
        self.topApprovalSummary = topApprovalSummary
        self.updatedAt = updatedAt
    }
}

public struct DiscoveredBridge: Identifiable, Sendable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var host: String
    public var port: Int
    public var bridgeId: String?
    public var protocolVersion: Int

    public init(
        id: String,
        name: String,
        host: String,
        port: Int,
        bridgeId: String? = nil,
        protocolVersion: Int
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.bridgeId = bridgeId
        self.protocolVersion = protocolVersion
    }
}

public struct QuotaBucket: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var window: String
    public var remainingFraction: Double
    public var remainingPercent: Int
    public var resetTime: String?
    public var description: String?

    public init(
        id: String,
        name: String,
        window: String,
        remainingFraction: Double,
        remainingPercent: Int,
        resetTime: String? = nil,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.window = window
        self.remainingFraction = remainingFraction
        self.remainingPercent = remainingPercent
        self.resetTime = resetTime
        self.description = description
    }
}

public struct QuotaGroup: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var description: String?
    public var buckets: [QuotaBucket]

    public init(name: String, description: String? = nil, buckets: [QuotaBucket]) {
        self.name = name
        self.description = description
        self.buckets = buckets
    }
}

public struct QuotaUsage: Codable, Sendable, Equatable {
    public var available: Bool
    public var fetchedAt: String?
    public var description: String?
    public var groups: [QuotaGroup]
    public var agyError: String?

    public var antigravityError: String? { agyError ?? error }

    // DeepSeek 尚无额度来源，不能回退到其他引擎的数据。
    public func groups(for provider: AgentProvider) -> [QuotaGroup] {
        guard provider != .deepseek && provider != .claude else { return [] }
        return groups.filter {
            let isCodex = $0.name.lowercased().contains("codex")
            return provider == .codex ? isCodex : !isCodex
        }
    }

    public var error: String?

    public init(
        available: Bool,
        fetchedAt: String? = nil,
        description: String? = nil,
        groups: [QuotaGroup] = [],
        error: String? = nil
    ) {
        self.available = available
        self.fetchedAt = fetchedAt
        self.description = description
        self.groups = groups
        self.error = error
    }
}

public struct ModelOption: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String
    public var label: String

    public init(id: String, label: String) {
        self.id = id
        self.label = label
    }
}

public struct AvailableModels: Codable, Sendable, Equatable {
    public var fetchedAt: String?
    public var antigravity: [ModelOption]
    public var codex: [ModelOption]
    public var deepseek: [ModelOption]?
    public var claude: [ModelOption]?

    public var effectiveDeepSeek: [ModelOption] {
        if let deepseek, !deepseek.isEmpty { return deepseek }
        return [
            ModelOption(id: "deepseek-v4-pro", label: "DeepSeek V4 Pro"),
            ModelOption(id: "deepseek-flash", label: "DeepSeek V4.1 Flash"),
        ]
    }

    public var effectiveClaude: [ModelOption] {
        if let claude, !claude.isEmpty { return claude }
        return [
            ModelOption(id: "opus", label: "Claude Opus"),
            ModelOption(id: "sonnet", label: "Claude Sonnet"),
            ModelOption(id: "haiku", label: "Claude Haiku"),
        ]
    }

    public init(fetchedAt: String? = nil, antigravity: [ModelOption] = [], codex: [ModelOption] = [], deepseek: [ModelOption]? = nil, claude: [ModelOption]? = nil) {
        self.fetchedAt = fetchedAt
        self.antigravity = antigravity
        self.codex = codex
        self.deepseek = deepseek
        self.claude = claude
    }
}

public struct WorkspaceFolder: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var lastUsedAt: String?
    public var conversationCount: Int

    public init(path: String, name: String, lastUsedAt: String? = nil, conversationCount: Int = 0) {
        self.path = path
        self.name = name
        self.lastUsedAt = lastUsedAt
        self.conversationCount = conversationCount
    }
}

public struct ProjectFileEntry: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { path }
    public var name: String
    public var path: String
    public var isDirectory: Bool
    public var size: Int
    public var isText: Bool
    public var isImage: Bool?
    public var effectiveIsImage: Bool { isImage ?? false }
    public var tooLarge: Bool
    public var modifiedAt: String?
}

public struct ProjectDirectoryListing: Codable, Sendable, Equatable {
    public var path: String
    public var name: String
    public var parentPath: String?
    public var maxFileBytes: Int
    public var maxImageBytes: Int?
    public var truncated: Bool?
    public var entries: [ProjectFileEntry]
}

public struct ProjectTextFile: Codable, Sendable, Equatable {
    public static let hardMaxBytes = 5 * 1024 * 1024
    public var path: String
    public var name: String
    public var size: Int
    public var maxFileBytes: Int
    public var lineCount: Int
    public var language: String
    public var modifiedAt: String?
    public var content: String
}

public struct SkillOption: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { (provider ?? "") + ":" + name }
    // 保留原始值，未知引擎不能按默认引擎处理。
    public var provider: String?
    public var invocation: String { (provider == AgentProvider.codex.rawValue ? "$" : "/") + name }

    public func removingPrefix(from draft: String) -> String {
        guard draft.hasPrefix(invocation) else { return draft }
        let rest = draft.dropFirst(invocation.count)
        guard let first = rest.first else { return "" }
        guard first.isWhitespace else { return draft }
        return String(first == " " ? rest.dropFirst() : rest)
    }

    public func inserting(into draft: String, replacing previous: SkillOption?) -> String {
        let body = previous?.removingPrefix(from: draft) ?? draft
        return invocation + " " + removingPrefix(from: body)
    }

    public var name: String
    public var description: String
    public var source: String?
    public var featured: Bool?

    public var isFeatured: Bool { featured ?? false }

    public init(name: String, description: String = "", source: String? = nil, featured: Bool? = nil, provider: AgentProvider? = nil) {
        self.provider = provider?.rawValue
        self.name = name
        self.description = description
        self.source = source
        self.featured = featured
    }
}

public struct GitCommitSummary: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { hash }
    public var hash: String
    public var shortHash: String
    public var author: String
    public var date: String
    public var subject: String
    public var refs: [String]
}

public struct GitLogResponse: Codable, Sendable, Equatable {
    public var isGitRepo: Bool
    public var repoRoot: String?
    public var name: String
    public var branch: String?
    public var dirtyCount: Int
    public var commits: [GitCommitSummary]
    public var hasMore: Bool
}

public struct GitChangedFile: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: String { path }
    public var path: String
    public var additions: Int
    public var deletions: Int
    public var binary: Bool
}

public struct GitCommitDetail: Codable, Sendable, Equatable {
    public var hash: String
    public var shortHash: String
    public var author: String
    public var date: String
    public var subject: String
    public var body: String
    public var files: [GitChangedFile]
    public var totalAdditions: Int
    public var totalDeletions: Int
    public var diff: String
    public var diffTruncated: Bool
}
