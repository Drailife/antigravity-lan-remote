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
        let terminal = approvalJSON.replacingOccurrences(of: #""status":"pending""#, with: #""status":"approved","decision":"allow""#)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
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
        try await eventually { await http.requests.contains { $0.httpMethod == "POST" } }
        let duplicate = Task { await store.decideDetailed(approvalId: "a", decision: .allow) }
        let opposite = Task { await store.decide(approvalId: "a", decision: .deny) }
        await Task.yield()
        gate.continuation.yield(())
        gate.continuation.finish()
        #expect(await first.value)
        let duplicateOutcome = await duplicate.value
        #expect(duplicateOutcome == .applied || duplicateOutcome == .alreadyApplied)
        #expect(await !opposite.value)
        #expect(await http.requests.filter { $0.url?.path.hasSuffix("/decision") == true }.count == 1)
        #expect(store.pendingApprovals.isEmpty && store.inFlightApprovalIds.isEmpty)
        #expect(store.recentApprovals.first?.decision == .allow)
        #expect(store.lastError?.contains("允许") == true)
        #expect(await store.decideDetailed(approvalId: "a", decision: .allow) == .alreadyApplied)
        store.disconnect()
    }
}

@MainActor @Test func approvalConflictsRequireMatchingConfirmedDecision() async throws {
    let cases: [(ApprovalStatus?, ApprovalDecision?, ApprovalDecision, Bool, String?)] = [
        (.denied, .deny, .deny, true, nil),
        (.denied, .deny, .allow, false, "拒绝"),
        (.expired, .ask, .ask, false, "超时"),
        (.approved, nil, .allow, false, "无法确认"),
        (nil, nil, .allow, false, "无法确认"),
    ]
    let pending = try fixture(ApprovalRequest.self, approvalJSON)
    for (status, decision, submitted, accepted, message) in cases {
        var terminal = pending
        terminal.status = status ?? .pending
        terminal.decision = decision
        let recent = try String(decoding: BridgeCoding.encoder().encode(status == nil ? [] : [terminal]), as: UTF8.self)
        let http = MockHTTP { request in
            if request.httpMethod == "POST" {
                return (409, #"{"error":{"code":"APPROVAL_ALREADY_RESOLVED","message":"done"}}"#)
            }
            #expect(request.url?.query() == "status=recent")
            return (200, #"{"approvals":\#(recent)}"#)
        }
        let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
            LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
        })
        store.connect(profile: testProfile)
        defer { store.disconnect() }
        var notifications: [String] = []
        store.onApprovalResolved = { notifications.append($0) }
        store.apply(event: .approvalRequested(pending))

        let expected: ApprovalDecisionOutcome = accepted ? .alreadyApplied : .conflict(status: status, decision: decision)
        #expect(await store.decideDetailed(approvalId: pending.id, decision: submitted) == expected)
        #expect(store.pendingApprovals.isEmpty)
        #expect(store.recentApprovals == (status == nil ? [] : [terminal]))
        #expect(notifications == [pending.id])
        if let message { #expect(store.lastError?.contains(message) == true) } else { #expect(store.lastError == nil) }
        #expect(await store.decide(approvalId: pending.id, decision: submitted) == accepted)
        #expect(await http.requests.map(\.httpMethod) == ["POST", "GET"])
    }
}

@MainActor @Test func websocketResolutionConfirmsConflictWhenRecentHistoryIsUnavailable() async throws {
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let http = MockHTTP { request in
        if request.httpMethod == "POST" {
            return (409, #"{"error":{"code":"APPROVAL_ALREADY_RESOLVED","message":"done"}}"#)
        }
        for await _ in gate.stream { break }
        throw URLError(.timedOut)
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    let pending = try fixture(ApprovalRequest.self, approvalJSON)
    store.apply(event: .approvalRequested(pending))
    var notifications: [String] = []
    store.onApprovalResolved = { notifications.append($0) }
    let submit = Task { await store.decideDetailed(approvalId: pending.id, decision: .allow) }
    try await eventually { await http.requests.contains { $0.httpMethod == "GET" } }
    #expect(store.pendingApprovals.isEmpty)
    store.apply(event: .approvalResolved(.init(id: pending.id, status: .approved, decision: .allow, resolvedBy: "watch")))
    gate.continuation.finish()

    #expect(await submit.value == .alreadyApplied)
    #expect(store.recentApprovals.first?.resolvedBy == "watch")
    #expect(notifications == [pending.id])
    #expect(store.lastError == nil)
}

@MainActor @Test func ruleUpdatesSendTopLevelFieldsWithoutOverwritingProjectOverrides() async throws {
    let serverJSON = rulesJSON.replacingOccurrences(of: #"{"denyCommandPatterns":["x"]}"#,
        with: #"{"denyCommandPatterns":["mac-only"],"autoApproveSafe":true,"readOnlyTools":[]}"#)
    let http = MockHTTP { _ in (200, serverJSON) }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    let editedRules = try fixture(ApprovalRules.self, rulesJSON)
    #expect(await store.saveRules(editedRules))
    #expect(await store.setAutoApproveSafe(false))
    #expect(await store.setRespectHostTurboMode(false))
    #expect(store.rules?.projectOverrides["p"] == ProjectRuleOverride(
        autoApproveSafe: true, readOnlyTools: [], denyCommandPatterns: ["mac-only"]
    ))
    let bodies = try await http.requests.map { request in
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path == "/api/v1/rules")
        return try BridgeCoding.decoder().decode([String: JSONValue].self, from: #require(request.httpBody))
    }
    #expect(bodies == [
        ["autoAllowReadOnly": .bool(true), "respectHostTurboMode": .bool(true), "autoApproveSafe": .bool(false),
         "readOnlyTools": .array([]), "allowCommandPatterns": .array([]), "denyCommandPatterns": .array([]),
         "highRiskPatterns": .array([])],
        ["autoApproveSafe": .bool(false)],
        ["respectHostTurboMode": .bool(false)],
    ])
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

@MainActor @Test func lateTranscriptPagePreservesLiveOrderAndVersions() async throws {
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let timestamp = Date(timeIntervalSince1970: 100)
    func item(_ id: String, text: String? = nil) -> TranscriptItem {
        TranscriptItem(id: id, conversationId: "c", role: .assistant, kind: .text,
                       text: text ?? id, timestamp: timestamp)
    }
    let page = [item("first"), item("existing", text: "stale"), item("second"), item("overlap", text: "stale")]
    let pageJSON = try String(decoding: BridgeCoding.encoder().encode(page), as: UTF8.self)
    let http = MockHTTP { _ in
        for await _ in gate.stream { break }
        return (200, #"{"conversationId":"c","items":\#(pageJSON)}"#)
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    func delta(_ items: [TranscriptItem]) {
        store.apply(event: .transcriptDelta(.init(conversationId: "c", items: items)))
    }
    delta([item("existing")])
    let load = Task { await store.loadTranscript(conversationId: "c") }
    try await eventually { await http.requests.count == 1 }
    delta([item("existing"), item("overlap"), item("live-z"), item("live-a")])
    delta([item("live-z", text: "updated")])
    #expect(store.transcriptsByConversation["c"]?.map(\.id) == ["existing", "overlap", "live-z", "live-a"])
    gate.continuation.finish()
    await load.value

    #expect(store.transcriptsByConversation["c"] == [
        item("first"), item("existing"), item("second"), item("overlap"), item("live-z", text: "updated"), item("live-a"),
    ])
}

@MainActor @Test func overlappingOlderPageKeepsLiveVersions() async throws {
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let http = MockHTTP { request in
        let prefix: String
        if request.url?.query()?.contains("beforeEventId") == true {
            for await _ in gate.stream { break }
            prefix = [0, 9].map { itemJSON.replacingOccurrences(of: #""i""#, with: "\"\($0)\"") }.joined(separator: ",")
        } else {
            prefix = (9..<90).map { itemJSON.replacingOccurrences(of: #""i""#, with: "\"\($0)\"") }.joined(separator: ",")
        }
        return (200, #"{"conversationId":"c","items":[\#(prefix)]}"#)
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    await store.loadTranscript(conversationId: "c")
    #expect(store.olderCursor["c"] == "10")
    let load = Task { await store.loadOlderTranscript(conversationId: "c") }
    try await eventually { await http.requests.count == 2 }
    var live = try fixture(TranscriptItem.self, itemJSON)
    live.id = "9"
    live.text = "now complete"
    store.apply(event: .transcriptDelta(.init(conversationId: "c", items: [live])))
    gate.continuation.finish()
    await load.value

    let transcript = try #require(store.transcriptsByConversation["c"])
    #expect(transcript.map(\.id) == ["0"] + (9..<90).map(String.init))
    #expect(transcript[1] == live)
}

@MainActor @Test func snapshotRestoresActiveTranscriptSubscriptionsAfterForegroundRecovery() async throws {
    let sockets = [MockSocket(), MockSocket()]
    let pool = SocketPool(sockets)
    let http = MockHTTP { request in
        switch request.url?.path {
        case "/api/v1/approvals": return (200, #"{"approvals":[]}"#)
        case "/api/v1/rules": return (200, rulesJSON)
        case "/api/v1/devices": return (200, #"{"devices":[]}"#)
        case "/api/v1/conversations/c/transcript": return (200, #"{"conversationId":"c","items":[]}"#)
        default: return (200, "{}")
        }
    }
    let bridge = LanBridgeClient(profile: testProfile, httpTransport: http, wsTransportFactory: { pool.next() })
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { _, _ in bridge })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    await store.subscribeTranscript(conversationId: "c")
    try await eventually { await sockets[0].hasCommand("subscribe") }
    await bridge.disconnect()
    try await eventually { store.connectionState == .disconnected }
    store.handleAppDidBecomeActive()
    try await eventually { await !sockets[1].requests.isEmpty }
    let snapshot = #"{"mode":"remote","hostName":"Mac","pendingApprovals":[],"conversations":[]}"#
    sockets[1].incoming.continuation.yield(#"{"type":"snapshot","seq":1,"payload":\#(snapshot)}"#)
    try await eventually { await sockets[1].hasCommand("subscribe") }
    sockets[1].incoming.continuation.yield(#"{"type":"snapshot","seq":2,"payload":\#(snapshot)}"#)
    sockets[1].incoming.continuation.yield(#"{"type":"transcript.delta","seq":3,"payload":{"conversationId":"c","items":[\#(itemJSON)]}}"#)
    try await eventually {
        let transcriptRequests = await http.requests.filter { $0.url?.path.hasSuffix("/transcript") == true }
        return store.transcriptsByConversation["c"]?.first?.id == "i" && transcriptRequests.count == 2
    }
    #expect(await sockets[1].commands.count == 1)
}

@MainActor @Test func approvalSnapshotAndRefreshRemoveNotificationsForDisappearedApprovals() async throws {
    let first = try fixture(ApprovalRequest.self, approvalJSON)
    var other = first
    other.id = "still-pending"
    let remaining = other
    let recent = try String(decoding: BridgeCoding.encoder().encode([remaining]), as: UTF8.self)
    let http = MockHTTP { request in
        switch request.url?.path {
        case "/api/v1/approvals":
            return request.url?.query() == "status=pending" ? (200, #"{"approvals":\#(recent)}"#) : (200, #"{"approvals":[]}"#)
        case "/api/v1/conversations": return (200, #"{"conversations":[]}"#)
        case "/api/v1/status":
            return (200, #"{"mode":"remote","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":1,"activeConversationCount":0}"#)
        case "/api/v1/rules": return (200, rulesJSON)
        case "/api/v1/devices": return (200, #"{"devices":[]}"#)
        default: return (200, "{}")
        }
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, platform in
        LanBridgeClient(profile: p, platform: platform, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { store.disconnect() }
    var resolved: [String] = []
    store.onApprovalResolved = { resolved.append($0) }
    store.apply(event: .approvalRequested(first))
    store.apply(event: .approvalRequested(remaining))
    let snapshot = ServerEvent.snapshot(.init(mode: .remote, hostName: "Mac", pendingApprovals: [remaining], conversations: []))
    store.apply(event: snapshot)
    store.apply(event: snapshot)
    #expect(resolved == [first.id])

    var next = first
    next.id = "offline-resolution"
    store.apply(event: .approvalRequested(next))
    await store.refreshAll()
    await store.refreshAll()
    #expect(store.pendingApprovals == [remaining])
    #expect(resolved == [first.id, next.id])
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
