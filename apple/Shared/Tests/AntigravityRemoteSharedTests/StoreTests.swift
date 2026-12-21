import Foundation
import Network
import Testing
@testable import AntigravityRemoteShared

@MainActor @Test func snapshotsAndReplay() throws {
    let suite = "test.agy." + UUID().uuidString
    defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
    let snapshots = AppGroupSnapshotStore(suiteName: suite)
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), snapshotStore: snapshots)
    let a = try fixture(ApprovalRequest.self, approvalJSON)
    let q = try fixture(RemoteQuestion.self, questionJSON)
    let c = try fixture(ConversationSummary.self, conversationJSON)
    let item = try fixture(TranscriptItem.self, itemJSON)
    var requested = 0, questions = 0, stopped = 0
    store.onApprovalRequested = { _ in requested += 1 }
    store.onQuestionRequested = { _ in questions += 1 }
    store.onTaskStopped = { _ in stopped += 1 }
    for _ in 0..<2 {
        store.apply(event: .approvalRequested(a))
        store.apply(event: .questionRequested(q))
        store.apply(event: .transcriptDelta(.init(conversationId: "c", items: [item, item])))
        store.apply(event: .taskStopped(.init(conversationId: "c", title: "stop")))
    }
    #expect(requested == 1 && questions == 1 && stopped == 1)
    #expect(store.transcriptsByConversation["c"] == [item])
    store.apply(event: .snapshot(.init(mode: .remote, hostName: "Mac", pendingApprovals: [a,a],
                                       pendingQuestions: [q,q], conversations: [c,c], connectedDevices: [])))
    #expect(store.pendingQuestions == [q])
    #expect(store.pendingApprovals == [a])
    #expect(store.conversations == [c])
    #expect(snapshots.load()?.pendingApprovalCount == 1)
    #expect(snapshots.load()?.runningConversationCount == 1)
    store.apply(event: .conversationUpdated(c))
    store.apply(event: .modeChanged(.desk))
    let resolution = ServerEvent.approvalResolved(.init(id: "a", status: .approved, decision: .allow, resolvedBy: "watch"))
    store.apply(event: resolution)
    store.apply(event: resolution)
    store.apply(event: .approvalRequested(a))
    store.apply(event: .questionAnswered(.init(id: "q", status: "answered")))
    store.apply(event: .questionRequested(q))
    #expect(store.pendingApprovals.isEmpty && store.pendingQuestions.isEmpty)
    #expect(store.recentApprovals.map(\.resolvedBy) == ["watch"])
    let persisted = AppGroupSnapshotStore(suiteName: suite).load()
    #expect(persisted?.hostName == "Mac" && persisted?.mode == .desk)
    #expect(persisted?.pendingApprovalCount == 0 && persisted?.topApprovalSummary == nil)
    #expect(requested == 1 && questions == 1)
}

@MainActor @Test func concurrentDecisionsAndConflict() async throws {
    for conflict in [false, true] {
        let terminal = approvalJSON.replacingOccurrences(of: #""pending""#, with: #""approved""#)
        let gate = AsyncStream<Void>.makeStream()
        let http = MockHTTP { req in
            if req.url?.path.hasSuffix("/decision") == true {
                for await _ in gate.stream { break }
                return conflict ? (409, #"{"error":{"code":"APPROVAL_ALREADY_RESOLVED","message":"done"}}"#)
                                : (200, #"{"approval":\#(terminal)}"#)
            }
            if req.url?.path.hasSuffix("/approvals") == true { return (200, #"{"approvals":[\#(terminal)]}"#) }
            return (200, "{}")
        }
        let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
            LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
        })
        store.connect(profile: testProfile)
        let a = try fixture(ApprovalRequest.self, approvalJSON)
        store.apply(event: .approvalRequested(a))
        let first = Task { await store.decide(approvalId: "a", decision: .allow) }
        try await eventually { store.inFlightApprovalIds.contains("a") }
        let duplicate = Task { await store.decide(approvalId: "a", decision: .deny) }
        await Task.yield()
        gate.continuation.yield(())
        gate.continuation.finish()
        #expect(await first.value)
        #expect(await duplicate.value)
        #expect(await http.requests.filter { $0.url?.path.hasSuffix("/decision") == true }.count == 1)
        #expect(store.pendingApprovals.isEmpty && store.inFlightApprovalIds.isEmpty)
        #expect(store.lastError == nil)
        store.disconnect()
    }
}

@MainActor @Test func profilePersistenceAndDiscoveryMetadata() async throws {
    let credentials = InMemoryCredentialStore()
    let store = ApprovalStore(credentialStore: credentials, clientFactory: { p, _ in
        LanBridgeClient(profile: p, httpTransport: MockHTTP { _ in (200, "{}") }, wsTransportFactory: { MockSocket() })
    })
    store.addAndConnect(profile: testProfile)
    var changed = testProfile
    changed.tailscaleHost = "100.65.0.1"
    store.updateProfile(changed)
    #expect(credentials.loadProfiles() == [changed])
    #expect(credentials.loadSelectedHostId() == changed.id)
    store.loadSavedProfiles()
    #expect(store.activeProfile == changed)
    store.removeProfile(id: changed.id)
    #expect(credentials.loadProfiles().isEmpty)
    #expect(store.activeProfile == nil && credentials.loadSelectedHostId() == nil)
    let bridge = BonjourDiscovery.bridge(name: "instance", host: "10.1.2.3", port: 5555,
                                        txt: ["id":"bridge","host":"My Mac","ver":"2"])
    #expect(bridge == DiscoveredBridge(id: "bridge", name: "My Mac", host: "10.1.2.3", port: 5555, bridgeId: "bridge", protocolVersion: 2))
}
