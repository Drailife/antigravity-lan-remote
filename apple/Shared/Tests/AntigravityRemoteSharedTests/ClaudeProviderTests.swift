import Foundation
import Testing
import AntigravityRemoteShared

private let legacyStatusJSON = #"{"mode":"desk","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":1}"#
private let claudeStatusJSON = #"{"claudeAvailable":true,\#(legacyStatusJSON.dropFirst())"#

@Test func claudeProviderRoundTrip() throws {
    let provider = AgentProvider.claude
    #expect(provider.rawValue == "claude")
    let data = try JSONEncoder().encode(provider)
    #expect(String(decoding: data, as: UTF8.self) == #""claude""#)
    #expect(try JSONDecoder().decode(AgentProvider.self, from: data) == .claude)

    let summary = ConversationSummary(id: "claude:session", title: "Claude session", runState: .idle,
                                      pendingApprovalCount: 0, updatedAt: Date(), provider: .claude)
    #expect(summary.effectiveProvider == .claude)
}

@Test func claudeBridgeStatusAvailability() throws {
    let unavailableJSON = #"{"claudeAvailable":false,\#(legacyStatusJSON.dropFirst())"#
    #expect(try fixture(BridgeStatus.self, claudeStatusJSON).claudeAvailable == true)
    #expect(try fixture(BridgeStatus.self, unavailableJSON).claudeAvailable == false)
    #expect(try fixture(BridgeStatus.self, legacyStatusJSON).claudeAvailable == nil)
}

@Test func claudeModelOptionsAndFallbacks() throws {
    let advertised = try fixture(AvailableModels.self,
                                 #"{"antigravity":[],"codex":[],"claude":[{"id":"sonnet","label":"Preferred Sonnet"}]}"#)
    let preferred = [ModelOption(id: "sonnet", label: "Preferred Sonnet")]
    #expect(advertised.claude == preferred)
    #expect(advertised.effectiveClaude == preferred)

    let omitted = try fixture(AvailableModels.self, #"{"antigravity":[],"codex":[]}"#)
    let empty = try fixture(AvailableModels.self, #"{"antigravity":[],"codex":[],"claude":[]}"#)
    let defaults = [
        ModelOption(id: "opus", label: "Claude Opus"),
        ModelOption(id: "sonnet", label: "Claude Sonnet"),
        ModelOption(id: "haiku", label: "Claude Haiku"),
    ]
    #expect(omitted.claude == nil)
    #expect(empty.claude == [])
    #expect(omitted.effectiveClaude == defaults)
    #expect(empty.effectiveClaude == defaults)
}

@Test func claudeCapabilityIsSentOnHTTPAndWebSocket() async throws {
    let http = MockHTTP { _ in (200, claudeStatusJSON) }
    let socket = MockSocket(failure: .unauthorized)
    let client = LanBridgeClient(profile: testProfile, httpTransport: http, wsTransportFactory: { socket })

    _ = try await client.fetchStatus()
    let stream = await client.connectEvents()
    defer { withExtendedLifetime(stream) {} }
    try await eventually { await socket.closed }

    let httpRequest = try #require(await http.requests.first)
    let socketRequest = try #require(await socket.requests.first)
    #expect(httpRequest.url?.path == "/api/v1/status")
    #expect(socketRequest.url?.path == "/ws")
    for request in [httpRequest, socketRequest] {
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(request.value(forHTTPHeaderField: "X-Client-Capabilities") == "deepseek,claude")
    }
}

@MainActor @Test func claudeStoreRefreshAndDisconnectReset() async {
    let http = MockHTTP { request in
        switch request.url?.path {
        case "/api/v1/status": return (200, claudeStatusJSON)
        case "/api/v1/approvals": return (200, #"{"approvals":[]}"#)
        case "/api/v1/conversations": return (200, #"{"conversations":[]}"#)
        case "/api/v1/rules": return (200, rulesJSON)
        case "/api/v1/devices": return (200, #"{"devices":[]}"#)
        case "/api/v1/notifications":
            return (200, #"{"bark":{"enabled":false,"serverUrl":"","deviceKey":"","group":"","sound":"","notifyOnApproval":false,"notifyOnTaskStopped":false,"notifyOnQuestion":false,"notifyOnError":false}}"#)
        default:
            Issue.record("Unexpected request \(request)")
            return (404, "{}")
        }
    }
    let store = ApprovalStore(credentialStore: InMemoryCredentialStore(), clientFactory: { profile, platform in
        LanBridgeClient(profile: profile, platform: platform, httpTransport: http,
                        wsTransportFactory: { MockSocket() })
    })

    #expect(!store.claudeAvailable)
    store.connect(profile: testProfile)
    await store.refreshAll()
    #expect(store.claudeAvailable)
    #expect(store.lastError == nil)
    store.disconnect()
    #expect(!store.claudeAvailable)
}
