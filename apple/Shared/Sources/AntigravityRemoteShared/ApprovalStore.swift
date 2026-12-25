import Foundation
import Observation

private func unique<T: Identifiable>(_ items: [T]) -> [T] {
    var seen: Set<T.ID> = []
    return items.filter { seen.insert($0.id).inserted }
}

private let optimisticPrefix = "local_optimistic_"

private extension ApprovalDecision {
    var terminalStatus: ApprovalStatus {
        switch self {
        case .allow: .approved
        case .deny: .denied
        case .ask: .deferredToMac
        }
    }
}

private extension ApprovalRequest {
    var resolution: ApprovalResolvedPayload {
        .init(id: id, status: status, decision: decision, resolvedBy: resolvedBy, resolvedAt: resolvedAt)
    }

    func resolved(with payload: ApprovalResolvedPayload) -> Self {
        var approval = self
        approval.status = payload.status
        approval.decision = payload.decision
        approval.resolvedBy = payload.resolvedBy
        approval.resolvedAt = payload.resolvedAt
        return approval
    }
}

private func retainUnreconciledItems(_ existing: [TranscriptItem], incoming: [TranscriptItem]) -> [TranscriptItem] {
    guard !incoming.isEmpty else { return existing }
    let incomingUserTexts = Set(
        incoming
            .filter { $0.role == .user && $0.kind == .text }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    )
    let latestIncomingTs = incoming.map(\.timestamp).max() ?? .distantPast
    return existing.filter { item in
        if item.id.hasPrefix(optimisticPrefix) {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if incomingUserTexts.contains(trimmed) || latestIncomingTs > item.timestamp.addingTimeInterval(30) {
                return false
            }
        }
        return true
    }
}

private func mergeTranscript(existing: [TranscriptItem], incoming: [TranscriptItem]) -> [TranscriptItem] {
    guard !incoming.isEmpty else { return existing }
    let incoming = unique(incoming)
    let updates = Dictionary(uniqueKeysWithValues: incoming.map { ($0.id, $0) })
    let existing = retainUnreconciledItems(existing, incoming: incoming)
    let keptIds = Set(existing.map(\.id))
    return existing.map { updates[$0.id] ?? $0 } + incoming.filter { !keptIds.contains($0.id) }
}

private func mergeTranscriptHistory(existing: [TranscriptItem], page: [TranscriptItem],
                                    initialIds: Set<String>, liveIds: Set<String>) -> [TranscriptItem] {
    guard !page.isEmpty else { return existing }
    let page = unique(page)
    let pageIds = Set(page.map(\.id))
    let existing = retainUnreconciledItems(existing, incoming: page)
    let live = Dictionary(uniqueKeysWithValues: existing.filter { liveIds.contains($0.id) }.map { ($0.id, $0) })
    let liveTailIds = liveIds.subtracting(initialIds)
    let cached = existing.filter { !liveTailIds.contains($0.id) && !$0.id.hasPrefix(optimisticPrefix) }
    let cachedIndices = Dictionary(uniqueKeysWithValues: cached.enumerated().map { ($0.element.id, $0.offset) })
    var index = 0
    var merged: [TranscriptItem] = []
    for item in page {
        // Shared IDs anchor cached history even when multiple rows have the same timestamp.
        if let anchor = cachedIndices[item.id], anchor >= index {
            merged.append(contentsOf: cached[index..<anchor].filter { !pageIds.contains($0.id) })
            index = anchor + 1
        } else {
            while index < cached.count, !pageIds.contains(cached[index].id), cached[index].timestamp <= item.timestamp {
                merged.append(cached[index])
                index += 1
            }
        }
        merged.append(live[item.id] ?? item)
    }
    merged.append(contentsOf: cached[index...].filter { !pageIds.contains($0.id) })
    merged.append(contentsOf: existing.filter {
        !pageIds.contains($0.id) && (liveTailIds.contains($0.id) || $0.id.hasPrefix(optimisticPrefix))
    })
    return merged
}

@Observable @MainActor public final class ApprovalStore {
    public private(set) var connectionState: ConnectionState = .disconnected
    public private(set) var isTransientlyReconnecting: Bool = false
    private var lastConnectedEndpoint: String?
    private var reconnectGraceTask: Task<Void, Never>?

    public var isEffectivelyConnected: Bool {
        if case .connected = connectionState { return true }
        return isTransientlyReconnecting
    }

    public var effectiveConnectedEndpoint: String? {
        if case let .connected(endpoint) = connectionState { return endpoint }
        return isTransientlyReconnecting ? lastConnectedEndpoint : nil
    }
    public private(set) var mode: RemoteMode = .desk
    public private(set) var hostName = ""
    public var codexAvailable: Bool = false
    public var codexDesktopAvailable: Bool?
    public var deepseekAvailable: Bool = false
    public var claudeAvailable: Bool = false
    public var hostTurboMode: Bool = false
    public private(set) var pendingApprovals: [ApprovalRequest] = []
    public private(set) var recentApprovals: [ApprovalRequest] = []
    public private(set) var pendingQuestions: [RemoteQuestion] = []
    public private(set) var historyMonths = 0

    public func setHistoryMonths(_ months: Int) {
        guard [0, 1, 3, 6, 12].contains(months), months != historyMonths else { return }
        historyMonths = months
        revision += 1
        conversations = visibleHistory(conversations)
        if let bridge = client { startEvents(bridge) }
    }

    private func visibleHistory(_ rows: [ConversationSummary]) -> [ConversationSummary] {
        guard let since = historyStart(historyMonths) else { return rows }
        return rows.filter { $0.updatedAt >= since || $0.runState != .idle || $0.pendingApprovalCount > 0 }
    }

    public private(set) var conversations: [ConversationSummary] = []
    public private(set) var stoppedByUser: Set<String> = []
    public private(set) var olderCursor: [String: String] = [:]
    public private(set) var loadingOlder: Set<String> = []
    public private(set) var transcriptsByConversation: [String: [TranscriptItem]] = [:]
    public private(set) var devices: [DeviceInfo] = []
    public private(set) var rules: ApprovalRules?
    public var notificationSettings: NotificationSettings?
    public private(set) var quotaUsage: QuotaUsage?
    public private(set) var isLoadingQuota = false
    public private(set) var availableModels = AvailableModels()
    public private(set) var workspaces: [WorkspaceFolder] = []
    public private(set) var inFlightApprovalIds: Set<String> = []
    public private(set) var lastError: String?
    public private(set) var activeProfile: HostProfile?
    public private(set) var savedProfiles: [HostProfile] = []

    public var onApprovalRequested: (@MainActor (ApprovalRequest) -> Void)?
    public var onApprovalResolved: (@MainActor (String) -> Void)?
    public var onTaskStopped: (@MainActor (TaskStoppedPayload) -> Void)?
    public var onQuestionRequested: (@MainActor (RemoteQuestion) -> Void)?

    public func clearError() {
        lastError = nil
    }

    private struct DecisionSubmission {
        let decision: ApprovalDecision
        let task: Task<ApprovalDecisionOutcome, Never>
    }

    private enum ApprovalResolution {
        case confirmed(ApprovalResolvedPayload)
        case unconfirmed
    }

    private struct TranscriptLoad {
        let id = UUID()
        var liveIds: Set<String> = []
    }

    private let credentials: any SecureCredentialStore
    private let snapshotStore: AppGroupSnapshotStore?
    private let platform: String
    private let makeClient: @Sendable (HostProfile, String) -> LanBridgeClient
    @ObservationIgnored private var client: LanBridgeClient?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var decisions: [String: DecisionSubmission] = [:]
    @ObservationIgnored private var resolved: [String: ApprovalResolution] = [:]
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var stops: [String: TaskStoppedPayload] = [:]
    @ObservationIgnored private var activeTranscriptIds: Set<String> = []
    @ObservationIgnored private var transcriptAccessOrder: [String] = []
    @ObservationIgnored private var transcriptLoads: [String: TranscriptLoad] = [:]
    @ObservationIgnored private var mediaCache: [String: Data] = [:]
    @ObservationIgnored private var mediaCacheOrder: [String] = []
    @ObservationIgnored private var mediaCacheBytes: Int = 0
    @ObservationIgnored private let maxMediaCacheItems = 80
    @ObservationIgnored private let maxMediaCacheBytes = 40 * 1024 * 1024
    @ObservationIgnored private let maxCachedTranscripts = 24
    @ObservationIgnored private let maxTrackedResolvedIds = 500
    @ObservationIgnored private var quotaRefresh: Task<Void, Never>?
    @ObservationIgnored private var metadataRefresh: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var notificationSaveRevision = 0
    @ObservationIgnored private var lastSnapshot: ComplicationSnapshot?

    public init(credentialStore: any SecureCredentialStore = KeychainCredentialStore(),
                snapshotStore: AppGroupSnapshotStore? = nil, platform: String = "ios",
                clientFactory: (@Sendable (HostProfile, String) -> LanBridgeClient)? = nil) {
        self.credentials = credentialStore
        self.snapshotStore = snapshotStore
        self.platform = platform
        self.makeClient = clientFactory ?? { LanBridgeClient(profile: $0, platform: $1) }
    }

    public func loadSavedProfiles() {
        do {
            savedProfiles = try credentials.loadProfiles()
            if let selected = savedProfiles.first(where: { $0.id == credentials.loadSelectedHostId() }) {
                connect(profile: selected)
            }
        } catch { lastError = error.localizedDescription }
    }

    @discardableResult private func persist(_ change: (inout [HostProfile]) -> Void) -> Bool {
        do {
            var profiles = try credentials.loadProfiles()
            change(&profiles)
            try credentials.saveProfiles(profiles)
            savedProfiles = profiles
            return true
        } catch { lastError = error.localizedDescription; return false }
    }

    public func addAndConnect(profile: HostProfile) {
        if persist({ profiles in profiles.removeAll { $0.id == profile.id }; profiles.append(profile) }) {
            connect(profile: profile)
        }
    }

    public var activeDisplayName: String {
        if let profile = activeProfile {
            return profile.displayName
        }
        let raw = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "未配对设备" }
        return raw.hasSuffix(".local") ? String(raw.dropLast(6)) : raw
    }

    public func updateProfile(_ profile: HostProfile) {
        guard persist({ profiles in
            if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile }
        }) else { return }
        if let current = activeProfile, current.id == profile.id {
            let networkUnchanged =
                current.lanHost == profile.lanHost &&
                current.tailscaleHost == profile.tailscaleHost &&
                current.port == profile.port &&
                current.useTLS == profile.useTLS &&
                current.tlsFingerprint == profile.tlsFingerprint &&
                current.remoteEndpoint == profile.remoteEndpoint &&
                current.connectionPreference == profile.connectionPreference &&
                current.deviceToken == profile.deviceToken
            if networkUnchanged {
                activeProfile = profile
            } else {
                connect(profile: profile)
            }
        }
    }

    public func removeProfile(id: String) {
        guard persist({ $0.removeAll { $0.id == id } }) else { return }
        if activeProfile?.id == id { disconnect() }
    }

    public func connect(profile: HostProfile) {
        if activeProfile == profile && connectionState != .disconnected { return }
        reset()
        activeProfile = profile
        hostName = profile.hostName
        credentials.saveSelectedHostId(profile.id)
        let bridge = makeClient(profile, platform)
        client = bridge
        connectionState = .connecting
        saveSnapshot()
        startEvents(bridge)
    }

    private func startEvents(_ bridge: LanBridgeClient) {
        streamTask?.cancel()
        let months = historyMonths
        streamTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let events = await bridge.connectEvents(historyMonths: months)
            for await notification in events {
                guard let self, self.client === bridge, !Task.isCancelled else { break }
                switch notification {
                case let .connectionState(state):
                    self.updateConnectionState(state)
                case let .event(event):
                    self.apply(event: event)
                    if case .snapshot = event {
                        Task { [weak self] in
                            guard let self, self.client === bridge else { return }
                            let conversations = self.activeTranscriptIds
                            for convId in conversations {
                                guard self.client === bridge else { return }
                                if self.activeTranscriptIds.contains(convId) {
                                    await bridge.subscribe(conversationId: convId)
                                }
                            }
                            async let details: Void = self.refreshDetails(bridge)
                            for convId in conversations {
                                guard self.client === bridge else { return }
                                guard self.activeTranscriptIds.contains(convId) else { continue }
                                await self.loadTranscript(conversationId: convId)
                            }
                            await details
                        }
                    }
                }
            }
        }
    }

    public func disconnect() {
        reset()
        credentials.saveSelectedHostId(nil)
        saveSnapshot()
    }

    private func reset() {
        quotaRefresh?.cancel()
        quotaRefresh = nil
        metadataRefresh?.cancel()
        metadataRefresh = nil
        streamTask?.cancel()
        streamTask = nil
        if let old = client { Task { await old.disconnect() } }
        client = nil
        activeProfile = nil
        reconnectGraceTask?.cancel()
        reconnectGraceTask = nil
        isTransientlyReconnecting = false
        lastConnectedEndpoint = nil
        connectionState = .disconnected
        mode = .desk
        hostName = ""
        codexAvailable = false
        deepseekAvailable = false
        codexDesktopAvailable = nil
        claudeAvailable = false
        hostTurboMode = false
        pendingApprovals = []
        recentApprovals = []
        pendingQuestions = []
        conversations = []
        transcriptsByConversation = [:]
        olderCursor = [:]
        loadingOlder = []
        stoppedByUser = []
        devices = []
        rules = nil
        notificationSettings = nil
        inFlightApprovalIds = []
        quotaUsage = nil
        isLoadingQuota = false
        availableModels = AvailableModels()
        workspaces = []
        mediaCache.removeAll()
        mediaCacheOrder.removeAll()
        mediaCacheBytes = 0
        activeTranscriptIds.removeAll()
        transcriptAccessOrder.removeAll()
        transcriptLoads.removeAll()
        for decision in decisions.values { decision.task.cancel() }
        decisions = [:]
        lastError = nil
        resolved = [:]
        answered = []
        stops = [:]
        revision += 1
    }

    private func saveSnapshot() {
        guard let snapshotStore else { return }
        var snapshot = ComplicationSnapshot(hostName: hostName, mode: mode, pendingApprovalCount: pendingApprovals.count,
                                            runningConversationCount: conversations.filter { $0.runState == .running }.count,
                                            topApprovalSummary: pendingApprovals.first?.redactedPreview,
                                            updatedAt: lastSnapshot?.updatedAt ?? .distantPast)
        guard snapshot != lastSnapshot else { return }
        snapshot.updatedAt = Date()
        snapshotStore.save(snapshot)
        lastSnapshot = snapshot
    }

    public func apply(event: ServerEvent) {
        switch event {
        case let .snapshot(snapshot):
            if hostName != snapshot.hostName { hostName = snapshot.hostName }
            if mode != snapshot.mode { mode = snapshot.mode }
            replacePendingApprovals(snapshot.pendingApprovals)
            let nextQuestions = unique((snapshot.pendingQuestions ?? []).filter { $0.status == "pending" && !answered.contains($0.id) })
            if pendingQuestions != nextQuestions { pendingQuestions = nextQuestions }
            let nextConversations = unique(visibleHistory(snapshot.conversations))
            if conversations != nextConversations { conversations = nextConversations }
            let nextDevices = unique(snapshot.connectedDevices ?? [])
            if devices != nextDevices { devices = nextDevices }
        case let .approvalRequested(approval):
            guard approval.status == .pending, resolved[approval.id] == nil,
                  !pendingApprovals.contains(where: { $0.id == approval.id }) else { return }
            pendingApprovals.append(approval)
            saveSnapshot()
            onApprovalRequested?(approval)
        case let .approvalResolved(payload):
            guard payload.status != .pending else { return }
            if let approval = pendingApprovals.first(where: { $0.id == payload.id })
                ?? recentApprovals.first(where: { $0.id == payload.id }) {
                record(approval.resolved(with: payload))
            } else {
                markResolved(payload.id, as: .confirmed(payload))
            }
        case let .conversationUpdated(conversation):
            guard !visibleHistory([conversation]).isEmpty else {
                conversations.removeAll { $0.id == conversation.id }
                return
            }
            if let idx = conversations.firstIndex(where: { $0.id == conversation.id }), conversations[idx] == conversation {
                return
            }
            conversations = unique([conversation] + conversations).sorted { $0.updatedAt > $1.updatedAt }
            if conversation.runState == .running {
                stops[conversation.id] = nil
                stoppedByUser.remove(conversation.id)
            }
        case let .conversationDeleted(conversationId):
            conversations.removeAll { $0.id == conversationId }
            transcriptsByConversation[conversationId] = nil
            activeTranscriptIds.remove(conversationId)
            transcriptAccessOrder.removeAll { $0 == conversationId }
            transcriptLoads[conversationId] = nil
            stops[conversationId] = nil
            olderCursor[conversationId] = nil
            stoppedByUser.remove(conversationId)
        case let .transcriptDelta(delta):
            transcriptLoads[delta.conversationId]?.liveIds.formUnion(delta.items.map(\.id))
            transcriptsByConversation[delta.conversationId] = mergeTranscript(
                existing: transcriptsByConversation[delta.conversationId] ?? [],
                incoming: delta.items
            )
            touchTranscriptCache(delta.conversationId)
            return
        case let .taskStopped(payload):
            guard stops[payload.conversationId] != payload else { return }
            stops[payload.conversationId] = payload
            if payload.terminationReason == "aborted" { stoppedByUser.insert(payload.conversationId) }
            onTaskStopped?(payload)
            return
        case let .modeChanged(newMode): mode = newMode
        case let .questionRequested(question):
            guard question.status == "pending", !answered.contains(question.id),
                  !pendingQuestions.contains(where: { $0.id == question.id }) else { return }
            pendingQuestions.append(question)
            onQuestionRequested?(question)
        case let .questionAnswered(payload):
            trackAnswered(payload.id)
            pendingQuestions.removeAll { $0.id == payload.id }
        case .pong, .unknown: return
        }
        revision += 1
        saveSnapshot()
    }

    private func replacePendingApprovals(_ approvals: [ApprovalRequest]) {
        let next = unique(approvals.filter { $0.status == .pending && resolved[$0.id] == nil })
        guard next != pendingApprovals else { return }
        let nextIds = Set(next.map(\.id))
        let removed = pendingApprovals.filter { !nextIds.contains($0.id) }
        pendingApprovals = next
        for approval in removed { onApprovalResolved?(approval.id) }
    }

    private func markResolved(_ id: String, as resolution: ApprovalResolution) {
        let firstResolution = resolved[id] == nil
        if firstResolution, resolved.count >= maxTrackedResolvedIds {
            let recentIds = Set(recentApprovals.prefix(200).map(\.id))
            resolved = resolved.filter { recentIds.contains($0.key) }
        }
        resolved[id] = resolution
        pendingApprovals.removeAll { $0.id == id }
        if firstResolution { onApprovalResolved?(id) }
    }

    private func trackAnswered(_ id: String) {
        if answered.count >= maxTrackedResolvedIds {
            answered.removeAll(keepingCapacity: true)
        }
        answered.insert(id)
    }

    private func touchTranscriptCache(_ conversationId: String) {
        transcriptAccessOrder.removeAll { $0 == conversationId }
        transcriptAccessOrder.append(conversationId)
        evictInactiveTranscriptsIfNeeded()
    }

    private func evictInactiveTranscriptsIfNeeded() {
        guard transcriptsByConversation.count > maxCachedTranscripts else { return }
        let runningIds = Set(conversations.filter { $0.runState == .running }.map(\.id))
        for candidate in transcriptAccessOrder where transcriptsByConversation.count > maxCachedTranscripts {
            if activeTranscriptIds.contains(candidate) || runningIds.contains(candidate) { continue }
            transcriptsByConversation.removeValue(forKey: candidate)
            transcriptLoads[candidate] = nil
            olderCursor.removeValue(forKey: candidate)
            transcriptAccessOrder.removeAll { $0 == candidate }
        }
    }

    private func storeMediaCache(_ data: Data, forKey key: String) {
        if let existing = mediaCache[key] {
            mediaCacheBytes -= existing.count
            mediaCacheOrder.removeAll { $0 == key }
        }
        mediaCache[key] = data
        mediaCacheOrder.append(key)
        mediaCacheBytes += data.count
        while (mediaCacheOrder.count > maxMediaCacheItems || mediaCacheBytes > maxMediaCacheBytes),
              let oldest = mediaCacheOrder.first, oldest != key {
            mediaCacheOrder.removeFirst()
            if let removed = mediaCache.removeValue(forKey: oldest) {
                mediaCacheBytes = max(0, mediaCacheBytes - removed.count)
            }
        }
    }

    private func record(_ result: ApprovalRequest) {
        var approval = result
        if approval.decision == nil, let final = confirmedResolution(approval.id), final.status == approval.status {
            approval.decision = final.decision
        }
        recentApprovals = unique([approval] + recentApprovals)
        markResolved(approval.id, as: .confirmed(approval.resolution))
    }

    // Ignore a response (including its error) if the user selected a different host while it was in flight.
    private func perform<T: Sendable>(_ bridge: LanBridgeClient,
                                      _ work: () async throws -> T, apply: (T) -> Void) async -> Bool {
        guard client === bridge else { return false }
        do {
            let value = try await work()
            guard client === bridge else { return false }
            apply(value)
            return true
        } catch {
            if client === bridge && !(error is CancellationError) { lastError = error.localizedDescription }
            return false
        }
    }

    private func refreshRecentApprovals(_ bridge: LanBridgeClient, before: Int) async {
        _ = await perform(bridge, { try await bridge.fetchApprovals(status: "recent") }) { recent in
            if before == revision { recentApprovals = unique(recent) }
        }
    }

    private func refreshRules(_ bridge: LanBridgeClient) async {
        _ = await perform(bridge, { try await bridge.fetchRules() }) { rules = $0 }
    }

    private func refreshDevices(_ bridge: LanBridgeClient) async {
        _ = await perform(bridge, { try await bridge.fetchDevices() }) { devices = unique($0) }
    }

    private func refreshDetails(_ bridge: LanBridgeClient) async {
        let before = revision
        async let recentTask: Void = refreshRecentApprovals(bridge, before: before)
        async let rulesTask: Void = refreshRules(bridge)
        async let devicesTask: Void = refreshDevices(bridge)
        async let notificationsTask: Void = refreshNotificationSettings(bridge)
        async let tlsPinTask: Void = syncLanTlsPinIfTrusted(bridge)
        _ = await (recentTask, rulesTask, devicesTask, notificationsTask, tlsPinTask)
    }

    /// Securely upgrades an existing HTTP LAN profile to pinned HTTPS/WSS when verified
    /// over a CA-trusted remote HTTPS channel with matching bridgeId and Bearer token.
    private func syncLanTlsPinIfTrusted(_ bridge: LanBridgeClient) async {
        guard client === bridge,
              let current = activeProfile,
              await bridge.isUsingRemoteTLS()
        else { return }
        guard let health = try? await bridge.fetchAuthenticatedHealth(),
              client === bridge,
              health.bridgeId == current.id,
              health.tlsEnabled == true,
              let rawPin = health.tlsFingerprint?.lowercased(),
              CertificatePinningValidator.validFingerprint(rawPin)
        else { return }
        if !current.useTLS || current.tlsFingerprint?.lowercased() != rawPin {
            var upgraded = current
            upgraded.useTLS = true
            upgraded.tlsFingerprint = rawPin
            updateProfile(upgraded)
        }
    }

    private func refreshStatus(_ bridge: LanBridgeClient, before: Int) async {
        _ = await perform(bridge, { try await bridge.fetchStatus() }) { status in
            codexDesktopAvailable = status.codexDesktopAvailable
            let nextCodex = status.codexAvailable ?? false
            if codexAvailable != nextCodex { codexAvailable = nextCodex }
            let nextDeepSeek = status.deepseekAvailable ?? false
            if deepseekAvailable != nextDeepSeek { deepseekAvailable = nextDeepSeek }
            let nextClaude = status.claudeAvailable ?? false
            if claudeAvailable != nextClaude { claudeAvailable = nextClaude }
            let nextTurbo = status.hostTurboMode ?? false
            if hostTurboMode != nextTurbo { hostTurboMode = nextTurbo }
            if before == revision {
                if mode != status.mode { mode = status.mode }
                if hostName != status.hostName { hostName = status.hostName }
            }
        }
    }

    private func refreshPendingApprovals(_ bridge: LanBridgeClient, before: Int) async {
        _ = await perform(bridge, { try await bridge.fetchApprovals() }) { approvals in
            if before == revision { replacePendingApprovals(approvals) }
        }
    }

    private func refreshConversationsList(_ bridge: LanBridgeClient, before: Int) async {
        _ = await perform(bridge, { try await bridge.fetchConversations(limit: 160) }) { values in
            if before == revision {
                let nextConversations = unique(visibleHistory(values))
                if conversations != nextConversations { conversations = nextConversations }
            }
        }
    }

    public func refreshAll() async {
        guard let bridge = client else { return }
        lastError = nil
        let before = revision

        async let statusTask: Void = refreshStatus(bridge, before: before)
        async let approvalsTask: Void = refreshPendingApprovals(bridge, before: before)
        async let conversationsTask: Void = refreshConversationsList(bridge, before: before)
        async let detailsTask: Void = refreshDetails(bridge)
        _ = await (statusTask, approvalsTask, conversationsTask, detailsTask)
        saveSnapshot()
    }

    public func decide(approvalId: String, decision: ApprovalDecision, reason: String? = nil, rememberRule: Bool = false) async -> Bool {
        switch await decideDetailed(approvalId: approvalId, decision: decision, reason: reason, rememberRule: rememberRule) {
        case .applied, .alreadyApplied: true
        case .conflict, .failed: false
        }
    }

    public func decideDetailed(approvalId: String, decision: ApprovalDecision, reason: String? = nil,
                               rememberRule: Bool = false) async -> ApprovalDecisionOutcome {
        guard let bridge = client, !Task.isCancelled else { return .failed }
        while let existing = decisions[approvalId] {
            if existing.decision == decision { return await existing.task.value }
            // An opposite decision must be evaluated against the first request's actual terminal state.
            _ = await existing.task.value
            guard client === bridge, !Task.isCancelled else { return .failed }
        }
        if resolved[approvalId] != nil || recentApprovals.contains(where: { $0.id == approvalId && $0.status != .pending }) {
            return alreadyResolvedOutcome(approvalId, requested: decision)
        }
        inFlightApprovalIds.insert(approvalId)
        let task = Task<ApprovalDecisionOutcome, Never> {
            defer {
                if client === bridge {
                    decisions[approvalId] = nil
                    inFlightApprovalIds.remove(approvalId)
                }
            }
            guard !Task.isCancelled else { return .failed }
            return await submit(bridge, approvalId: approvalId, decision: decision, reason: reason, rememberRule: rememberRule)
        }
        decisions[approvalId] = DecisionSubmission(decision: decision, task: task)
        return await task.value
    }

    private func confirmedResolution(_ id: String) -> ApprovalResolvedPayload? {
        if case let .confirmed(payload) = resolved[id], payload.decision != nil || payload.status == .expired {
            return payload
        }
        if let recent = recentApprovals.first(where: { $0.id == id && $0.status != .pending }) {
            return recent.resolution
        }
        if case let .confirmed(payload) = resolved[id] { return payload }
        return nil
    }

    private func alreadyResolvedOutcome(_ id: String, requested: ApprovalDecision) -> ApprovalDecisionOutcome {
        let final = confirmedResolution(id)
        if final?.status == requested.terminalStatus, final?.decision == requested { return .alreadyApplied }
        if final?.status == .expired {
            lastError = "此审批已超时，请在 Mac 上查看后续状态。"
        } else if let final, let decision = final.decision, final.status == decision.terminalStatus {
            lastError = switch decision {
            case .allow: "此审批已被允许。"
            case .deny: "此审批已被拒绝。"
            case .ask: "此审批已交回 Mac 确认。"
            }
        } else {
            lastError = "此审批已结束，暂时无法确认最终结果。"
        }
        return .conflict(status: final?.status, decision: final?.decision)
    }

    private func submit(_ bridge: LanBridgeClient, approvalId: String, decision: ApprovalDecision,
                        reason: String?, rememberRule: Bool) async -> ApprovalDecisionOutcome {
        do {
            var approval = try await bridge.decideApproval(id: approvalId, decision: decision, reason: reason, rememberRule: rememberRule)
            guard client === bridge else { return .failed }
            guard approval.id == approvalId, approval.status != .pending else {
                lastError = "审批结果无法确认，请刷新后查看。"
                return .failed
            }
            if approval.status == decision.terminalStatus, approval.decision == nil { approval.decision = decision }
            record(approval)
            revision += 1
            saveSnapshot()
            if approval.status == decision.terminalStatus, approval.decision == decision { return .applied }
            return alreadyResolvedOutcome(approvalId, requested: decision)
        } catch BridgeClientError.approvalAlreadyResolved {
            guard client === bridge else { return .failed }
            let pending = pendingApprovals.first { $0.id == approvalId }
            if resolved[approvalId] == nil { markResolved(approvalId, as: .unconfirmed) }
            revision += 1
            saveSnapshot()
            let history = try? await bridge.fetchApprovals(status: "recent")
            guard client === bridge else { return .failed }
            if let result = history?.first(where: { $0.id == approvalId && $0.status != .pending }) {
                record(result)
                revision += 1
            } else if let pending, let final = confirmedResolution(approvalId) {
                record(pending.resolved(with: final))
                revision += 1
            }
            return alreadyResolvedOutcome(approvalId, requested: decision)
        } catch {
            if client === bridge, !(error is CancellationError) { lastError = error.localizedDescription }
            return .failed
        }
    }

    public func switchMode(_ mode: RemoteMode) async {
        guard let bridge = client else { return }
        _ = await perform(bridge, { try await bridge.setMode(mode) }) { self.apply(event: .modeChanged($0)) }
    }

    public func saveRules(_ rules: ApprovalRules) async -> Bool {
        await saveRulesPatch(.init(
            autoAllowReadOnly: rules.autoAllowReadOnly,
            respectHostTurboMode: rules.respectHostTurboMode,
            autoApproveSafe: rules.autoApproveSafe,
            readOnlyTools: rules.readOnlyTools,
            allowCommandPatterns: rules.allowCommandPatterns,
            denyCommandPatterns: rules.denyCommandPatterns,
            highRiskPatterns: rules.highRiskPatterns
        ))
    }

    public func setAutoApproveSafe(_ enabled: Bool) async -> Bool {
        await saveRulesPatch(.init(autoApproveSafe: enabled))
    }

    public func setRespectHostTurboMode(_ enabled: Bool) async -> Bool {
        await saveRulesPatch(.init(respectHostTurboMode: enabled))
    }

    private func saveRulesPatch(_ patch: ApprovalRulesPatch) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.updateRulesPatch(patch) }) { rules = $0 }
    }

    public func loadMedia(path: String, thumbnail: Bool = false) async -> Data? {
        let key = (thumbnail ? "thumb:" : "full:") + path
        if let cached = mediaCache[key] {
            mediaCacheOrder.removeAll { $0 == key }
            mediaCacheOrder.append(key)
            return cached
        }
        if thumbnail, let fullCached = mediaCache["full:" + path] {
            let fullKey = "full:" + path
            mediaCacheOrder.removeAll { $0 == fullKey }
            mediaCacheOrder.append(fullKey)
            return fullCached
        }
        guard let bridge = client else { return nil }
        guard let bytes = try? await bridge.fetchMedia(path: path, thumbnail: thumbnail), client === bridge else { return nil }
        storeMediaCache(bytes, forKey: key)
        return bytes
    }

    public func uploadMedia(data: Data, mimeType: String = "image/jpeg", conversationId: String? = nil) async -> TranscriptImage? {
        guard let bridge = client else { return nil }
        do {
            let uploaded = try await bridge.uploadMedia(data: data, mimeType: mimeType, conversationId: conversationId)
            guard client === bridge else { return nil }
            storeMediaCache(data, forKey: "full:" + uploaded.path)
            storeMediaCache(data, forKey: "thumb:" + uploaded.path)
            return TranscriptImage(path: uploaded.path, mimeType: uploaded.mimeType)
        } catch {
            if client === bridge { lastError = error.localizedDescription }
            return nil
        }
    }

    private func refreshNotificationSettings(_ bridge: LanBridgeClient) async {
        let before = notificationSaveRevision
        _ = await perform(bridge, { try await bridge.fetchNotificationSettings() }) {
            if before == notificationSaveRevision { notificationSettings = $0 }
        }
    }

    public func refreshNotificationSettings() async {
        guard let bridge = client else { return }
        await refreshNotificationSettings(bridge)
    }

    public func saveNotificationSettings(_ settings: NotificationSettings) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.updateNotificationSettings(settings) }) {
            notificationSaveRevision += 1
            notificationSettings = $0
        }
    }

    public func sendTestNotification() async -> NotificationTestResult {
        guard let bridge = client else { return NotificationTestResult(ok: false, error: "Not connected") }
        do {
            return try await bridge.sendTestNotification()
        } catch {
            return NotificationTestResult(ok: false, error: error.localizedDescription)
        }
    }

    public func loadTranscript(conversationId: String) async {
        guard let bridge = client else { return }
        let load = TranscriptLoad()
        let initialIds = Set((transcriptsByConversation[conversationId] ?? []).map(\.id))
        transcriptLoads[conversationId] = load
        defer {
            if transcriptLoads[conversationId]?.id == load.id { transcriptLoads[conversationId] = nil }
        }
        _ = await perform(bridge, { try await bridge.fetchTranscript(conversationId: conversationId, limit: 81) }) { page in
            guard let current = transcriptLoads[conversationId], current.id == load.id else { return }
            let items = Array(page.suffix(80))
            let existing = transcriptsByConversation[conversationId] ?? []
            if page.count <= 80 || !existing.contains(where: { $0.id == items.first?.id }) {
                olderCursor[conversationId] = page.count > 80 ? items.first?.id : nil
            }
            transcriptsByConversation[conversationId] = mergeTranscriptHistory(
                existing: existing, page: items, initialIds: initialIds, liveIds: current.liveIds
            )
            touchTranscriptCache(conversationId)
        }
    }

    public func loadOlderTranscript(conversationId id: String) async {
        guard let bridge = client, let cursor = olderCursor[id], loadingOlder.insert(id).inserted else { return }
        defer { if client === bridge { loadingOlder.remove(id) } }
        let loaded = transcriptsByConversation[id]?.count ?? 0
        let latestBeforeRequest = transcriptsByConversation[id]?.last?.id
        _ = await perform(bridge, {
            let page = try await bridge.fetchTranscript(conversationId: id, beforeEventId: cursor, limit: 81)
            // Older bridges ignore beforeEventId and return the newest page.
            if page.contains(where: { $0.id == cursor }) || (latestBeforeRequest != nil && page.last?.id == latestBeforeRequest) {
                let recent = try await bridge.fetchTranscript(conversationId: id, limit: loaded + 81)
                return Array(recent.prefix { $0.id != cursor }.suffix(81))
            }
            return page
        }) { page in
            guard olderCursor[id] == cursor else { return }
            let existing = transcriptsByConversation[id] ?? []
            let cached = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
            let items = Array(page.suffix(80))
            transcriptsByConversation[id] = unique(items.map { cached[$0.id] ?? $0 } + existing)
            olderCursor[id] = page.count > 80 ? items.first?.id : nil
        }
    }

    public func subscribeTranscript(conversationId: String) async {
        activeTranscriptIds.insert(conversationId)
        touchTranscriptCache(conversationId)
        await client?.subscribe(conversationId: conversationId)
    }

    public func unsubscribeTranscript(conversationId: String) async {
        activeTranscriptIds.remove(conversationId)
        evictInactiveTranscriptsIfNeeded()
        await client?.unsubscribe(conversationId: conversationId)
    }

    public func appendLocalNotice(conversationId: String, text: String) {
        let notice = TranscriptItem(
            id: optimisticPrefix + "notice_" + UUID().uuidString,
            conversationId: conversationId,
            role: .system,
            kind: .status,
            text: text,
            toolName: "model_switch",
            timestamp: Date()
        )
        transcriptsByConversation[conversationId] = mergeTranscript(
            existing: transcriptsByConversation[conversationId] ?? [],
            incoming: [notice]
        )
    }

    public func sendMessage(conversationId: String, text: String, model: String? = nil, images: [TranscriptImage] = [], delivery: FollowupMode? = nil, expectedTurnId: String? = nil, permissionMode: String? = nil) async -> Bool {
        guard let bridge = client else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty else { return false }
        let imagePaths = images.map(\.path)
        let ok = await perform(bridge, {
            try await bridge.sendMessage(
                conversationId: conversationId,
                text: trimmed,
                model: model,
                images: imagePaths.isEmpty ? nil : imagePaths, delivery: delivery, expectedTurnId: expectedTurnId, permissionMode: permissionMode
            )
        }) { _ in
            stoppedByUser.remove(conversationId)
            let optimistic = TranscriptItem(
                id: optimisticPrefix + UUID().uuidString,
                conversationId: conversationId,
                role: .user,
                kind: .text,
                text: trimmed.isEmpty ? "[图片]" : trimmed,
                images: images.isEmpty ? nil : images,
                timestamp: Date()
            )
            transcriptsByConversation[conversationId] = mergeTranscript(
                existing: transcriptsByConversation[conversationId] ?? [],
                incoming: [optimistic]
            )
        }
        if ok {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, self.client === bridge, !Task.isCancelled else { return }
                await self.loadTranscript(conversationId: conversationId)
            }
        }
        return ok
    }

    // WebSocket 重连和缓存能力检测不能决定 HTTP 请求是否可发送。
    public var canAttemptSend: Bool { client != nil && activeProfile != nil }

    private func updateConnectionState(_ next: ConnectionState) {
        let previous = connectionState
        connectionState = next
        switch next {
        case let .connected(endpoint):
            reconnectGraceTask?.cancel()
            reconnectGraceTask = nil
            isTransientlyReconnecting = false
            lastConnectedEndpoint = endpoint
        case let .reconnecting(attempt):
            let wasHealthy: Bool = {
                if case .connected = previous { return true }
                return isTransientlyReconnecting
            }()
            if attempt == 1 && wasHealthy && lastConnectedEndpoint != nil {
                beginReconnectGrace()
            } else {
                reconnectGraceTask?.cancel()
                reconnectGraceTask = nil
                isTransientlyReconnecting = false
            }
        case .connecting:
            if lastConnectedEndpoint == nil {
                isTransientlyReconnecting = false
            }
        case .disconnected:
            if !isTransientlyReconnecting {
                reconnectGraceTask?.cancel()
                reconnectGraceTask = nil
            }
        }
    }

    private func beginReconnectGrace() {
        isTransientlyReconnecting = true
        reconnectGraceTask?.cancel()
        reconnectGraceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, !Task.isCancelled else { return }
            self.isTransientlyReconnecting = false
            self.reconnectGraceTask = nil
        }
    }

    public func handleAppDidBecomeActive() {
        guard let bridge = client, activeProfile != nil else { return }
        switch connectionState {
        case .connected:
            Task { [weak self] in
                guard let self, self.client === bridge else { return }
                await self.refreshAll()
            }
        case .reconnecting, .disconnected:
            if lastConnectedEndpoint != nil {
                beginReconnectGrace()
            }
            startEvents(bridge)
        case .connecting:
            break
        }
    }

    public var connectionChannelLabel: String {
        if let endpoint = effectiveConnectedEndpoint {
            if let remoteHost = activeProfile?.remoteEndpoint?.host, !remoteHost.isEmpty, endpoint.contains(remoteHost) {
                return "VPS"
            }
            if let tsHost = activeProfile?.tailscaleHost, !tsHost.isEmpty, endpoint.contains(tsHost) {
                return "私网"
            }
            return "LAN"
        }
        switch connectionState {
        case .connected:
            return "LAN"
        case .connecting:
            return "连接中"
        case .reconnecting:
            return "重连中"
        case .disconnected:
            return "已断开"
        }
    }

    public func createConversation(prompt: String, title: String? = nil, provider: AgentProvider? = nil,
                                   cwd: String? = nil, sandbox: String? = nil,
                                   model: String? = nil, target: String? = nil,
                                   images: [TranscriptImage] = []) async -> Bool {
        let result = await createConversationAndReturnId(
            prompt: prompt, title: title, provider: provider, cwd: cwd, sandbox: sandbox, model: model, target: target, images: images
        )
        return result.ok
    }

    public func fetchCodexProjects() async -> [CodexProject]? {
        guard let bridge = client else { return nil }
        let projects = try? await bridge.fetchCodexProjects()
        guard client === bridge, !Task.isCancelled else { return nil }
        return projects
    }

    public func createConversationAndReturnId(
        prompt: String, title: String? = nil, provider: AgentProvider? = nil,
        cwd: String? = nil, sandbox: String? = nil,
        model: String? = nil, target: String? = nil, codexProject: String? = nil,
        images: [TranscriptImage] = []
    ) async -> (ok: Bool, conversationId: String?) {
        guard let bridge = client else { return (false, nil) }
        var createdId: String?
        let ok = await perform(bridge, {
            try await bridge.createConversation(
                prompt: prompt,
                title: title,
                provider: provider,
                cwd: cwd,
                sandbox: sandbox,
                model: model,
                target: target,
                codexProject: codexProject,
                images: images.isEmpty ? nil : images.map(\.path)
            )
        }) { id in
            createdId = id
        }
        if ok {
            await refreshAll()
        }
        return (ok, createdId)
    }

    public func refreshQuota(force: Bool = false) async {
        guard let bridge = client else { return }
        // 切换设备与 WebSocket 重连可能同时触发，复用同一台电脑的进行中请求。
        if let quotaRefresh { return await quotaRefresh.value }
        isLoadingQuota = true
        let task = Task { [weak self] in
            let usage = try? await bridge.fetchUsage(refresh: force)
            guard let self, self.client === bridge, !Task.isCancelled else { return }
            if let usage, self.quotaUsage != usage { self.quotaUsage = usage }
            self.isLoadingQuota = false
            self.quotaRefresh = nil
        }
        quotaRefresh = task
        await task.value
    }

    public func refreshModelsAndWorkspaces(force: Bool = false) async {
        guard let bridge = client else { return }
        if let metadataRefresh { return await metadataRefresh.value }
        let task = Task { [weak self] in
            async let modelsTask = try? bridge.fetchModels(refresh: force)
            async let workspacesTask = try? bridge.fetchWorkspaces()
            let (models, folders) = await (modelsTask, workspacesTask)
            guard let self, self.client === bridge, !Task.isCancelled else { return }
            if let models { self.availableModels = models }
            if let folders { self.workspaces = folders }
            self.metadataRefresh = nil
        }
        metadataRefresh = task
        await task.value
    }

    public func fetchSkills(provider: AgentProvider, refresh: Bool = false) async throws -> [SkillOption] {
        guard let bridge = client else { throw BridgeClientError.network("未连接到电脑") }
        let skills = try await bridge.fetchSkills(provider: provider, refresh: refresh)
        guard client === bridge else { throw CancellationError() }
        return skills
    }

    public func fetchProjectFiles(path: String) async throws -> ProjectDirectoryListing {
        guard let bridge = client else { throw BridgeClientError.network("未连接到电脑") }
        let result = try await bridge.fetchProjectFiles(path: path)
        guard client === bridge else { throw CancellationError() }
        return result
    }

    public func readProjectTextFile(path: String) async throws -> ProjectTextFile {
        guard let bridge = client else { throw BridgeClientError.network("未连接到电脑") }
        let result = try await bridge.readProjectTextFile(path: path)
        guard client === bridge else { throw CancellationError() }
        return result
    }

    public func fetchGitLog(path: String, limit: Int = 30, skip: Int = 0) async throws -> GitLogResponse {
        guard let bridge = client else { throw BridgeClientError.network("未连接到电脑") }
        let result = try await bridge.fetchGitLog(path: path, limit: limit, skip: skip)
        guard client === bridge else { throw CancellationError() }
        return result
    }

    public func fetchGitCommitDetail(path: String, hash: String) async throws -> GitCommitDetail {
        guard let bridge = client else { throw BridgeClientError.network("未连接到电脑") }
        let result = try await bridge.fetchGitCommitDetail(path: path, hash: hash)
        guard client === bridge else { throw CancellationError() }
        return result
    }

    public func openDesktopSession(id: String, fork: Bool, turnId: String? = nil) async -> ConversationSummary? {
        guard let bridge = client else { return nil }
        var target: ConversationSummary?
        _ = await perform(bridge, { try await bridge.openDesktopSession(id: id, fork: fork, turnId: turnId) }) { row in
            target = row
            if fork && !conversations.contains(where: { $0.id == row.id }) {
                conversations.insert(row, at: 0)
            }
        }
        return target
    }

    public func cancelConversation(id: String, expectedTurnId: String? = nil) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.cancelConversation(id: id, expectedTurnId: expectedTurnId) }) { _ in
            stoppedByUser.insert(id)
        }
    }

    public func deleteConversation(id: String) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.deleteConversation(id: id) }) { _ in
            apply(event: .conversationDeleted(id))
        }
    }

    public func archiveConversation(id: String) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.archiveConversation(id: id) }) { _ in
            apply(event: .conversationDeleted(id))
        }
    }

    public func renameConversation(id: String, title: String) async -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, let bridge = client else { return false }
        return await perform(bridge, { try await bridge.renameConversation(id: id, title: cleanTitle) }) { _ in
            if let idx = conversations.firstIndex(where: { $0.id == id }) {
                conversations[idx].title = cleanTitle
            }
        }
    }

    public func answerQuestion(id: String, selectedOption: String?, freeText: String? = nil) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.answerQuestion(id: id, selectedOption: selectedOption, freeText: freeText) }) { _ in
            apply(event: .questionAnswered(.init(id: id, status: "answered", selectedOption: selectedOption, freeText: freeText)))
        }
    }

    public func revokeDevice(deviceId: String) async {
        guard let bridge = client else { return }
        _ = await perform(bridge, { try await bridge.revokeDevice(deviceId: deviceId) }) { _ in
            devices.removeAll { $0.deviceId == deviceId }
        }
    }
}
