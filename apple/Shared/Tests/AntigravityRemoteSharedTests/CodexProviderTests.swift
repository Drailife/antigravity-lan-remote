import Foundation
import Testing
import AntigravityRemoteShared

private let statusJSON = #"{"mode":"desk","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":1}"#
private let availableJSON = #"{"codexAvailable":true,\#(statusJSON.dropFirst())"#
private let thread = "codex:thread_1234"

@Test func providerCompatibility() throws {
    let legacy = try fixture(ConversationSummary.self, conversationJSON)
    #expect(legacy.provider == nil)
    #expect(legacy.effectiveProvider == .antigravity)
    #expect(try fixture(BridgeStatus.self, statusJSON).codexAvailable == nil)
    #expect(try fixture(BridgeStatus.self, availableJSON).codexAvailable == true)
    for provider in AgentProvider.allCases {
        let json = #"{"provider":"\#(provider.rawValue)",\#(conversationJSON.dropFirst())"#
        let summary = try fixture(ConversationSummary.self, json)
        #expect(summary.provider == provider)
        #expect(summary.effectiveProvider == provider)
    }
}

@Test func codexRequestBodiesAndPendingStart() async throws {
    let http = MockHTTP { request in
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        switch request.url?.path {
        case "/api/v1/conversations":
            if body["prompt"] == "wait" {
                #expect(body == ["prompt": "wait", "provider": "codex"])
                return (200, #"{"ok":true,"provider":"codex","pending":true}"#)
            }
            #expect(body == ["prompt": "start", "provider": "codex", "title": "Title",
                             "cwd": "/work dir", "sandbox": "read-only"])
            return (200, #"{"ok":true,"provider":"codex","conversationId":"\#(thread)"}"#)
        case "/api/v1/conversations/\(thread)/cancel":
            #expect(body.isEmpty)
            #expect(request.httpBody == Data("{}".utf8))
            return (200, #"{"ok":true,"cancelled":true}"#)
        default:
            Issue.record("Unexpected URL \(request)")
            return (404, "{}")
        }
    }
    let client = LanBridgeClient(profile: testProfile, httpTransport: http)
    let id = try await client.createConversation(prompt: "start", title: "Title", provider: .codex,
                                                 cwd: "/work dir", sandbox: "read-only")
    #expect(id == thread)
    #expect(try await client.createConversation(prompt: "wait", provider: .codex) == nil)
    try await client.cancelConversation(id: thread)
    #expect(await http.requests.count == 3)
}

@Test func codexMutationsNeverFailOver() async {
    let http = MockHTTP { _ in throw URLError(.timedOut) }
    let client = LanBridgeClient(profile: testProfile, httpTransport: http)
    await #expect(throws: BridgeClientError.self) { try await client.cancelConversation(id: thread) }
    await #expect(throws: BridgeClientError.self) { try await client.createConversation(prompt: "x", provider: .codex) }
    let requests = await http.requests
    #expect(requests.map { $0.url?.host } == [testProfile.lanHost, testProfile.lanHost])
}

@MainActor @Test func codexStoreRefreshForwardingAndReset() async throws {
    let http = MockHTTP { request in
        switch request.url?.path {
        case "/api/v1/status": return (200, availableJSON)
        case "/api/v1/approvals": return (200, #"{"approvals":[]}"#)
        case "/api/v1/devices": return (200, #"{"devices":[]}"#)
        case "/api/v1/rules": return (200, rulesJSON)
        case "/api/v1/notifications":
            return (200, #"{"bark":{"enabled":false,"serverUrl":"","deviceKey":"","group":"","sound":"","notifyOnApproval":false,"notifyOnTaskStopped":false,"notifyOnQuestion":false,"notifyOnError":false}}"#)
        case "/api/v1/conversations":
            if request.httpMethod == "GET" { return (200, #"{"conversations":[]}"#) }
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body == ["prompt": "x", "title": "t", "provider": "codex", "cwd": "/tmp", "sandbox": "read-only"])
            return (200, #"{"ok":true,"pending":true}"#)
        case "/api/v1/conversations/\(thread)/cancel":
            return (200, #"{"ok":true,"cancelled":true}"#)
        default: return (404, "{}")
        }
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, _ in
        LanBridgeClient(profile: p, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    #expect(!store.codexAvailable)
    store.connect(profile: testProfile)
    await store.refreshAll()
    #expect(store.codexAvailable)
    let created = await store.createConversation(prompt: "x", title: "t", provider: .codex, cwd: "/tmp", sandbox: "read-only")
    #expect(created)
    #expect(await store.cancelConversation(id: thread))
    #expect(await http.requests.filter { $0.httpMethod == "POST" }.count == 2)
    store.disconnect()
    #expect(!store.codexAvailable)
    #expect(await store.cancelConversation(id: thread) == false)
    #expect(await store.createConversation(prompt: "x") == false)
}

@MainActor @Test func codexStoreIgnoresLateResponsesAfterDisconnect() async throws {
    let gate = AsyncStream<Void>.makeStream()
    let http = MockHTTP { request in
        for await _ in gate.stream { break }
        if request.url?.path == "/api/v1/status" { return (200, availableJSON) }
        return (409, #"{"error":{"code":"NOT_CANCELLABLE","message":"Already done"}}"#)
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, _ in
        LanBridgeClient(profile: p, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    let refresh = Task { await store.refreshAll() }
    let cancel = Task { await store.cancelConversation(id: thread) }
    try await eventually {
        let paths = await http.requests.compactMap { $0.url?.path }
        return paths.contains("/api/v1/status") && paths.contains("/api/v1/conversations/\(thread)/cancel")
    }
    store.disconnect()
    gate.continuation.finish()
    await refresh.value
    #expect(await cancel.value == false)
    #expect(!store.codexAvailable)
    #expect(store.lastError == nil)
}

@Test func antigravityStopRequiresSupportedModeAndActiveTask() throws {
    var item = try BridgeCoding.decoder().decode(ConversationSummary.self, from: Data(conversationJSON.utf8))
    item.provider = .antigravity
    item.runState = .running
    #expect(!item.canStopTask)
    item.agyStopMode = "request"
    #expect(item.canStopTask)
    item.runState = .waitingApproval
    #expect(item.canStopTask)
    item.agyStopMode = "process"
    #expect(item.canStopTask)
    item.runState = .cancelling
    #expect(!item.canStopTask)
    item.runState = .idle
    #expect(!item.canStopTask)
    item.provider = .codex
    item.runState = .running
    #expect(item.canStopTask)
}

@Test func followupModeSelectionAndTransport() async throws {
    var item = try BridgeCoding.decoder().decode(ConversationSummary.self, from: Data(conversationJSON.utf8))
    item.runState = .running
    item.provider = .codex
    item.codexDesktop = true
    #expect(item.followupMode == .steer)
    item.codexDesktop = false
    #expect(item.followupMode == .restart)
    item.provider = .deepseek
    #expect(item.followupMode == .restart)
    item.provider = .antigravity
    item.agyStopMode = "request"
    #expect(item.followupMode == .append)
    item.agyStopMode = nil
    #expect(item.followupMode == nil)
    item.agyStopMode = "process"
    #expect(item.followupMode == .restart)
    item.runState = .idle
    #expect(item.followupMode == nil)
    item.runState = .cancelling
    #expect(item.followupMode == nil)
    #expect(FollowupMode(rawValue: "queue") == nil)
    #expect(FollowupMode(rawValue: "clear") == nil)
    #expect(FollowupMode(rawValue: "append") == .append)
    let mock = MockHTTP { req in
        #expect(req.url?.path == "/api/v1/conversations/c/followup")
        let body = try JSONDecoder().decode([String:String].self, from: req.httpBody!)
        #expect(body["delivery"] == "steer" || body["delivery"] == "append")
        return (200, #"{"ok":true}"#)
    }
    try await LanBridgeClient(profile: testProfile, platform: "ios", httpTransport: mock)
        .sendMessage(conversationId: "c", text: "调整", delivery: .steer)
    try await LanBridgeClient(profile: testProfile, platform: "ios", httpTransport: mock)
        .sendMessage(conversationId: "c", text: "追加说明", delivery: .append)
}

@MainActor @Test func capabilityHintsDoNotBlockHTTPMessageAttempts() async throws {
    let http = MockHTTP { request in
        if request.url?.path == "/api/v1/conversations/c/messages" {
            return (200, #"{"ok":true}"#)
        }
        return (404, "{}")
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, _ in
        LanBridgeClient(profile: p, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    #expect(!store.canAttemptSend)
    store.connect(profile: testProfile)
    // 实时连接尚未建立，旧能力结果也不能拦截独立的 HTTP 发送。
    store.codexAvailable = false
    store.codexDesktopAvailable = false
    #expect(store.canAttemptSend)
    #expect(await store.sendMessage(conversationId: "c", text: "hello"))
    store.disconnect()
    #expect(!store.canAttemptSend)
}

@MainActor @Test func switchingHostClearsPreviousModelChoices() async {
    let http = MockHTTP { request in
        if request.url?.path == "/api/v1/models" {
            return (200, #"{"antigravity":[],"codex":[{"id":"old-host-model","label":"Old host"}]}"#)
        }
        if request.url?.path == "/api/v1/workspaces" { return (200, #"{"workspaces":[]}"#) }
        return (404, "{}")
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { p, _ in
        LanBridgeClient(profile: p, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    await store.refreshModelsAndWorkspaces()
    #expect(store.availableModels.codex.count == 1)
    var other = testProfile
    other.id = "other-host"
    store.connect(profile: other)
    #expect(store.availableModels.codex.isEmpty)
    #expect(store.workspaces.isEmpty)
    #expect(store.quotaUsage == nil)
    store.disconnect()
}

@MainActor @Test func overlappingHostRefreshesShareRequestsAndDiscardOldFiles() async throws {
    let gate = AsyncStream<Void>.makeStream()
    let http = MockHTTP { request in
        for await _ in gate.stream { break }
        switch request.url?.path {
        case "/api/v1/usage": return (200, #"{"available":true,"groups":[]}"#)
        case "/api/v1/models": return (200, #"{"antigravity":[],"codex":[]}"#)
        case "/api/v1/workspaces": return (200, #"{"workspaces":[]}"#)
        case "/api/v1/files/list": return (200, #"{"path":"/","name":"old","entries":[],"maxFileBytes":100}"#)
        default: return (404, "{}")
        }
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { profile, _ in
        LanBridgeClient(profile: profile, httpTransport: http, wsTransportFactory: { MockSocket() })
    })
    store.connect(profile: testProfile)
    defer { gate.continuation.finish(); store.disconnect() }
    let first = Task { await store.refreshQuota(force: true) }
    let second = Task { await store.refreshQuota() }
    let models = Task { await store.refreshModelsAndWorkspaces(force: true) }
    let duplicate = Task { await store.refreshModelsAndWorkspaces() }
    let files = Task { try await store.fetchProjectFiles(path: "/") }
    try await eventually { await http.requests.count >= 4 }
    #expect(store.isLoadingQuota)
    var other = testProfile
    other.id = "second"
    store.connect(profile: other)
    gate.continuation.finish()
    await first.value
    await second.value
    await models.value
    await duplicate.value
    await #expect(throws: CancellationError.self) { try await files.value }
    #expect(await http.requests.count == 4)
    #expect(!store.isLoadingQuota && store.quotaUsage == nil)
    await store.refreshQuota()
    #expect(store.quotaUsage?.available == true)
}

@Test func desktopTakeoverIsBoundToVisibleTurn() async throws {
    var item = try BridgeCoding.decoder().decode(ConversationSummary.self, from: Data(conversationJSON.utf8))
    item.provider = .codex
    item.codexDesktop = true
    item.runState = .running
    #expect(!item.canStopTask)
    item.codexTurnId = "t1"
    #expect(item.canStopTask)
    let http = MockHTTP { req in
        let body = try JSONDecoder().decode([String:String].self, from: req.httpBody!)
        #expect(body["expectedTurnId"] == "t1")
        if req.url?.lastPathComponent == "followup" { #expect(body["delivery"] == "takeover") }
        else { #expect(req.url?.lastPathComponent == "cancel") }
        return (200, #"{"ok":true}"#)
    }
    let client = LanBridgeClient(profile: testProfile, platform: "ios", httpTransport: http)
    try await client.cancelConversation(id: item.id, expectedTurnId: item.desktopTurn)
    try await client.sendMessage(conversationId: item.id, text: "接管", delivery: .takeover, expectedTurnId: item.desktopTurn)
    item.runState = .idle
    #expect(item.desktopTurn == nil)
}

@Test func desktopSessionRequiresExplicitForkAndValidatesIdentity() async throws {
    let http = MockHTTP { req in
        #expect(req.url?.lastPathComponent == "desktop-session")
        #expect(req.httpMethod == "POST")
        let body = try JSONDecoder().decode([String:String].self, from: req.httpBody!)
        if body["turnId"] != nil { #expect(body == ["action":"forkAt", "turnId":"turn_2"]) }
        let target = body["action"] == "forkAt" ? "codex:older_5678" : body["action"] == "fork" ? "codex:branch_5678" : thread
        return (200, #"{"id":"\#(target)","provider":"codex","codexDesktop":true,"title":"Test","runState":"idle","pendingApprovalCount":0,"updatedAt":"2026-12-08T07:10:00Z"}"#)
    }
    let client = LanBridgeClient(profile: testProfile, platform: "ios", httpTransport: http)
    #expect(try await client.openDesktopSession(id: thread, fork: true, turnId: "turn_2").id == "codex:older_5678")
    #expect(try await client.openDesktopSession(id: thread, fork: false).id == thread)
    #expect(try await client.openDesktopSession(id: thread, fork: true).id == "codex:branch_5678")
    await #expect(throws: BridgeClientError.self) {
        try await client.openDesktopSession(id: "codex:branch_5678", fork: true)
    }
}

@Test func desktopProjectsMatchRootsAndSendExplicitSelection() async throws {
    let http = MockHTTP { request in
        if request.url?.path == "/api/v1/codex-projects" {
            #expect(request.httpMethod == "GET")
            return (200, #"{"projects":[{"id":"a","name":"A","roots":["/work","C:\\Work"]},{"id":"b","name":"B","roots":["/work"]},{"id":"c","name":"C","roots":["/work/sub"]}]}"#)
        }
        #expect(request.url?.path == "/api/v1/conversations")
        let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
        #expect(body["codexProject"] == "id:b")
        #expect(body["cwd"] == "/work")
        return (200, #"{"conversationId":"codex:created"}"#)
    }
    let client = LanBridgeClient(profile: testProfile, httpTransport: http)
    let projects = try await client.fetchCodexProjects()
    #expect(CodexProject.matching(projects, cwd: "/work/").map(\.id) == ["a", "b"])
    #expect(CodexProject.matching(projects, cwd: "/work/sub/test").map(\.id) == ["c"])
    #expect(CodexProject.matching(projects, cwd: "/workspace").isEmpty)
    #expect(CodexProject.matching(projects, cwd: #"\\?\c:\WORK\demo"#).map(\.id) == ["a"])
    let id = try await client.createConversation(prompt: "x", provider: .codex, cwd: "/work", target: "desktop", codexProject: "id:b")
    #expect(id == "codex:created")
}
