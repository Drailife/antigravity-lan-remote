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

@MainActor @Test func transcriptPagesReachBeginning() async {
    for legacy in [false, true] {
        let http = MockHTTP { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let limit = Int(query.first { $0.name == "limit" }?.value ?? "") ?? 50
            let before = Int(query.first { $0.name == "beforeEventId" }?.value ?? "")
            let end = legacy ? 213 : before ?? 213
            let items = (max(0, end - limit)..<end).map { n in
                itemJSON.replacingOccurrences(of: #""i""#, with: "\"\(n)\"")
            }.joined(separator: ",")
            return (200, #"{"conversationId":"c","items":[\#(items)]}"#)
        }
        let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
            LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
        })
        store.connect(profile: testProfile)
        await store.loadTranscript(conversationId: "c")
        #expect(store.olderCursor["c"] == "133")
        await store.loadOlderTranscript(conversationId: "c")
        #expect(store.olderCursor["c"] == "53")
        await store.loadOlderTranscript(conversationId: "c")
        await store.loadTranscript(conversationId: "c")
        #expect(store.olderCursor["c"] == nil)
        #expect(store.transcriptsByConversation["c"]?.map(\.id) == (0..<213).map(String.init))
        store.apply(event: .taskStopped(.init(conversationId: "c", title: "stop", terminationReason: "aborted")))
        #expect(store.stoppedByUser.contains("c"))
        store.disconnect()
        #expect(store.stoppedByUser.isEmpty)
    }
}

@Test func completedAnswerCollapsesOnlyItsOwnProgress() {
    func piece(_ id: String, _ turn: String, role: TranscriptRole = .assistant, final: Bool = false) -> TranscriptItem {
        var item = TranscriptItem(id: id, conversationId: "c", role: role,
                                  kind: role == .tool ? .toolCall : .text, text: id, timestamp: Date())
        item.codexTurnId = turn
        if final { item.forkTurnId = turn }
        return item
    }
    let old = piece("interrupted", "previous")
    let user = piece("question", "a", role: .user)
    let progress = [piece("p1","a"),piece("t1","a",role:.tool),piece("p2","a"),piece("t2","a",role:.tool)]
    let final = piece("final","a",final:true)
    let next = piece("running","b")
    let rows = [old,user] + progress + [final,next]
    #expect(groupTranscriptItems(rows[...]) == [.single(old), .single(user), .answer(final: final, process: progress), .single(next)])
    #expect(groupTranscriptItems(rows[4...6]) == [.answer(final: final, process: Array(progress.suffix(2)))])
    #expect(groupTranscriptItems([old,final][...]) == [.single(old), .answer(final: final, process: [])])
    #expect(groupTranscriptItems(progress[...]).count == 4)
}

@MainActor @Test func transcriptCacheEvictsInactiveAndNotifiesResolved() async throws {
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: MockHTTP { _ in (200, "{}") }, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)

    var resolvedIds: [String] = []
    store.onApprovalResolved = { id in resolvedIds.append(id) }
    let a = try fixture(ApprovalRequest.self, approvalJSON)
    store.apply(event: .approvalRequested(a))
    store.apply(event: .approvalResolved(.init(id: a.id, status: .approved, decision: .allow, resolvedBy: "ios")))
    #expect(resolvedIds == [a.id])

    await store.subscribeTranscript(conversationId: "conv-0")
    for idx in 0..<30 {
        let item = TranscriptItem(id: "m-\(idx)", conversationId: "conv-\(idx)", role: .assistant, kind: .text, text: "hi", timestamp: Date())
        store.apply(event: .transcriptDelta(.init(conversationId: "conv-\(idx)", items: [item])))
    }
    #expect(store.transcriptsByConversation.count <= 24)
    #expect(store.transcriptsByConversation["conv-0"] != nil)
    #expect(store.transcriptsByConversation["conv-29"] != nil)
    store.disconnect()
}
