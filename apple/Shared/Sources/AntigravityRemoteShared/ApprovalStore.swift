import Foundation
import Observation

private func unique<T: Identifiable>(_ items: [T]) -> [T] {
    var seen: Set<T.ID> = []
    return items.filter { seen.insert($0.id).inserted }
}

@Observable @MainActor public final class ApprovalStore {
    public private(set) var connectionState: ConnectionState = .disconnected
    public private(set) var mode: RemoteMode = .desk
    public private(set) var hostName = ""
    public private(set) var pendingApprovals: [ApprovalRequest] = []
    public private(set) var recentApprovals: [ApprovalRequest] = []
    public private(set) var pendingQuestions: [RemoteQuestion] = []
    public private(set) var conversations: [ConversationSummary] = []
    public private(set) var transcriptsByConversation: [String: [TranscriptItem]] = [:]
    public private(set) var devices: [DeviceInfo] = []
    public private(set) var rules: ApprovalRules?
    public var notificationSettings: NotificationSettings?
    public private(set) var inFlightApprovalIds: Set<String> = []
    public private(set) var lastError: String?
    public private(set) var activeProfile: HostProfile?
    public private(set) var savedProfiles: [HostProfile] = []

    public var onApprovalRequested: (@MainActor (ApprovalRequest) -> Void)?
    public var onTaskStopped: (@MainActor (TaskStoppedPayload) -> Void)?
    public var onQuestionRequested: (@MainActor (RemoteQuestion) -> Void)?

    private let credentials: any SecureCredentialStore
    private let snapshotStore: AppGroupSnapshotStore?
    private let platform: String
    private let makeClient: @Sendable (HostProfile, String) -> LanBridgeClient
    @ObservationIgnored private var client: LanBridgeClient?
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var decisions: [String: Task<Bool, Never>] = [:]
    @ObservationIgnored private var resolved: Set<String> = []
    @ObservationIgnored private var answered: Set<String> = []
    @ObservationIgnored private var stops: [String: TaskStoppedPayload] = [:]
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

    public func updateProfile(_ profile: HostProfile) {
        guard persist({ profiles in
            if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile }
        }) else { return }
        if activeProfile?.id == profile.id { connect(profile: profile) }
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
        streamTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let events = await bridge.connectEvents()
            for await notification in events {
                guard let self, self.client === bridge, !Task.isCancelled else { break }
                switch notification {
                case let .connectionState(state): self.connectionState = state
                case let .event(event):
                    self.apply(event: event)
                    if case .snapshot = event {
                        Task { [weak self] in await self?.refreshDetails(bridge) }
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
        streamTask?.cancel()
        streamTask = nil
        if let old = client { Task { await old.disconnect() } }
        client = nil
        activeProfile = nil
        connectionState = .disconnected
        mode = .desk
        hostName = ""
        pendingApprovals = []
        recentApprovals = []
        pendingQuestions = []
        conversations = []
        transcriptsByConversation = [:]
        devices = []
        rules = nil
        notificationSettings = nil
        inFlightApprovalIds = []
        for decision in decisions.values { decision.cancel() }
        decisions = [:]
        lastError = nil
        resolved = []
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
            hostName = snapshot.hostName
            mode = snapshot.mode
            pendingApprovals = unique(snapshot.pendingApprovals.filter { $0.status == .pending && !resolved.contains($0.id) })
            pendingQuestions = unique((snapshot.pendingQuestions ?? []).filter { $0.status == "pending" && !answered.contains($0.id) })
            conversations = unique(snapshot.conversations)
            devices = unique(snapshot.connectedDevices ?? [])
        case let .approvalRequested(approval):
            guard approval.status == .pending, !resolved.contains(approval.id),
                  !pendingApprovals.contains(where: { $0.id == approval.id }) else { return }
            pendingApprovals.append(approval)
            saveSnapshot()
            onApprovalRequested?(approval)
        case let .approvalResolved(payload):
            resolved.insert(payload.id)
            if var approval = pendingApprovals.first(where: { $0.id == payload.id }) {
                approval.status = payload.status
                approval.decision = payload.decision
                approval.resolvedBy = payload.resolvedBy
                approval.resolvedAt = payload.resolvedAt
                record(approval)
            }
        case let .conversationUpdated(conversation):
            conversations = unique([conversation] + conversations).sorted { $0.updatedAt > $1.updatedAt }
            if conversation.runState == .running { stops[conversation.id] = nil }
        case let .transcriptDelta(delta):
            transcriptsByConversation[delta.conversationId] = unique((transcriptsByConversation[delta.conversationId] ?? []) + delta.items)
            return
        case let .taskStopped(payload):
            guard stops[payload.conversationId] != payload else { return }
            stops[payload.conversationId] = payload
            onTaskStopped?(payload)
            return
        case let .modeChanged(newMode): mode = newMode
        case let .questionRequested(question):
            guard question.status == "pending", !answered.contains(question.id),
                  !pendingQuestions.contains(where: { $0.id == question.id }) else { return }
            pendingQuestions.append(question)
            onQuestionRequested?(question)
        case let .questionAnswered(payload):
            answered.insert(payload.id)
            pendingQuestions.removeAll { $0.id == payload.id }
        case .pong, .unknown: return
        }
        revision += 1
        saveSnapshot()
    }

    private func record(_ approval: ApprovalRequest) {
        resolved.insert(approval.id)
        pendingApprovals.removeAll { $0.id == approval.id }
        recentApprovals = unique([approval] + recentApprovals)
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

    private func refreshDetails(_ bridge: LanBridgeClient) async {
        let before = revision
        _ = await perform(bridge, { try await bridge.fetchApprovals(status: "recent") }) { recent in
            if before == revision { recentApprovals = unique(recent) }
        }
        _ = await perform(bridge, { try await bridge.fetchRules() }) { rules = $0 }
        _ = await perform(bridge, { try await bridge.fetchDevices() }) { devices = unique($0) }
        await refreshNotificationSettings(bridge)
    }

    public func refreshAll() async {
        guard let bridge = client else { return }
        lastError = nil
        var before = revision
        _ = await perform(bridge, { try await bridge.fetchStatus() }) { status in
            if before == revision { mode = status.mode; hostName = status.hostName }
        }
        before = revision
        _ = await perform(bridge, { try await bridge.fetchApprovals() }) { values in
            if before == revision { pendingApprovals = unique(values.filter { $0.status == .pending && !resolved.contains($0.id) }) }
        }
        before = revision
        _ = await perform(bridge, { try await bridge.fetchConversations() }) { values in
            if before == revision { conversations = unique(values) }
        }
        saveSnapshot()
        await refreshDetails(bridge)
    }

    public func decide(approvalId: String, decision: ApprovalDecision, reason: String? = nil, rememberRule: Bool = false) async -> Bool {
        guard let bridge = client else { return false }
        if let existing = decisions[approvalId] { return await existing.value }
        if resolved.contains(approvalId) { return true }
        inFlightApprovalIds.insert(approvalId)
        let task = Task {
            defer {
                if client === bridge {
                    decisions[approvalId] = nil
                    inFlightApprovalIds.remove(approvalId)
                }
            }
            guard !Task.isCancelled else { return false }
            return await submit(bridge, approvalId: approvalId, decision: decision, reason: reason, rememberRule: rememberRule)
        }
        decisions[approvalId] = task
        return await task.value
    }

    private func submit(_ bridge: LanBridgeClient, approvalId: String, decision: ApprovalDecision,
                        reason: String?, rememberRule: Bool) async -> Bool {
        do {
            let approval = try await bridge.decideApproval(id: approvalId, decision: decision, reason: reason, rememberRule: rememberRule)
            guard client === bridge else { return false }
            record(approval)
        } catch BridgeClientError.approvalAlreadyResolved {
            guard client === bridge else { return false }
            resolved.insert(approvalId)
            pendingApprovals.removeAll { $0.id == approvalId }
            revision += 1
            saveSnapshot()
            if let history = try? await bridge.fetchApprovals(status: "recent"), client === bridge,
               let result = history.first(where: { $0.id == approvalId }) { record(result) }
        } catch {
            if client === bridge { lastError = error.localizedDescription }
            return false
        }
        guard client === bridge else { return false }
        revision += 1
        saveSnapshot()
        return true
    }

    public func switchMode(_ mode: RemoteMode) async {
        guard let bridge = client else { return }
        _ = await perform(bridge, { try await bridge.setMode(mode) }) { self.apply(event: .modeChanged($0)) }
    }

    public func saveRules(_ rules: ApprovalRules) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.updateRules(rules) }) { self.rules = $0 }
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
        _ = await perform(bridge, { try await bridge.fetchTranscript(conversationId: conversationId) }) { items in
            transcriptsByConversation[conversationId] = unique(items + (transcriptsByConversation[conversationId] ?? []))
        }
    }

    public func subscribeTranscript(conversationId: String) async { await client?.subscribe(conversationId: conversationId) }
    public func unsubscribeTranscript(conversationId: String) async { await client?.unsubscribe(conversationId: conversationId) }

    public func sendMessage(conversationId: String, text: String) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.sendMessage(conversationId: conversationId, text: text) }) { _ in }
    }

    public func createConversation(prompt: String, title: String? = nil) async -> Bool {
        guard let bridge = client else { return false }
        return await perform(bridge, { try await bridge.createConversation(prompt: prompt, title: title) }) { _ in }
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
