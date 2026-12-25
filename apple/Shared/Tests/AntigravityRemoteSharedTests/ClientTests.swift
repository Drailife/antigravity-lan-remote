import Foundation
import Testing
import AntigravityRemoteShared

actor MockHTTP: HTTPTransport {
    typealias Handler = @Sendable (URLRequest) async throws -> (Int, String)
    let handler: Handler
    private(set) var requests: [URLRequest] = []
    init(_ handler: @escaping Handler) { self.handler = handler }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (status, body) = try await handler(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func publicAndAuthenticatedEndpoints() async throws {
    let mock = MockHTTP { request in
        let url = try #require(request.url)
        let path = url.path
        let body = try request.httpBody.map { try JSONDecoder().decode([String: JSONValue].self, from: $0) } ?? [:]
        #expect(url.scheme == "https")
        #expect(url.port == 18765)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if !["/api/v1/health", "/api/v1/pair"].contains(path) {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
            #expect(request.value(forHTTPHeaderField: "X-Client-Platform") == "watchos")
            #expect(request.value(forHTTPHeaderField: "X-Protocol-Version") == "1")
        } else {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        switch (request.httpMethod, path) {
        case ("GET", "/api/v1/health"): return (200, #"{"bridgeId":"b","hostName":"Mac","protocolVersion":1,"remoteMode":"remote","pairingActive":true}"#)
        case ("POST", "/api/v1/pair"):
            #expect(body == ["pairCode":.string("123456"),"deviceName":.string("Watch"),"deviceType":.string("watchos"),"devicePublicId":.string("uuid")])
            return (200, #"{"deviceId":"d","deviceToken":"token","bridgeId":"b","hostName":"Mac"}"#)
        case ("GET", "/api/v1/status"): return (200, #"{"mode":"desk","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":0}"#)
        case ("PUT", "/api/v1/mode"):
            #expect(body == ["mode":.string("desk"),"deferPending":.bool(false)])
            return (200, #"{"mode":"desk","deferredCount":0}"#)
        case ("GET", "/api/v1/approvals"):
            #expect(query == [.init(name: "status", value: "recent")])
            return (200, #"{"approvals":[\#(approvalJSON)]}"#)
        case ("POST", "/api/v1/approvals/a/decision"):
            #expect(body == ["decision":.string("deny"),"reason":.string("no"),"rememberRule":.bool(true)])
            return (200, #"{"approval":\#(approvalJSON)}"#)
        case ("GET", "/api/v1/rules"): return (200, rulesJSON)
        case ("PUT", "/api/v1/rules"):
            #expect(body["autoAllowReadOnly"] == .bool(true))
            return (200, rulesJSON)
        case ("GET", "/api/v1/conversations"):
            #expect(query == [.init(name: "limit", value: "3")])
            return (200, #"{"conversations":[\#(conversationJSON)]}"#)
        case ("GET", "/api/v1/conversations/c/transcript"):
            #expect(query.contains(.init(name: "afterEventId", value: "a&b")))
            #expect(query.contains(.init(name: "limit", value: "7")))
            return (200, #"{"conversationId":"c","items":[\#(itemJSON)]}"#)
        case ("POST", "/api/v1/conversations/c/messages"):
            #expect(body == ["text":.string("hello")])
            return (200, #"{"ok":true,"conversationId":"c"}"#)
        case ("POST", "/api/v1/conversations"):
            #expect(body == ["prompt":.string("start"),"title":.string("Title")])
            return (200, #"{"ok":true}"#)
        case ("POST", "/api/v1/questions/q/answer"):
            #expect(body == ["selectedOption":.string("A")])
            return (200, #"{"question":\#(questionJSON)}"#)
        case ("GET", "/api/v1/devices"): return (200, #"{"devices":[{"deviceId":"d","deviceName":"Watch","deviceType":"watchos","online":true}]}"#)
        case ("DELETE", "/api/v1/devices/d"): return (200, #"{"revoked":true,"deviceId":"d"}"#)
        case ("POST", "/api/v1/ws-ticket"): return (200, #"{"ticket":"short","expiresAt":"2026-12-08T07:10:00Z"}"#)
        default: Issue.record("Unexpected request \(request)"); return (404, "{}")
        }
    }
    var profile = testProfile
    profile.useTLS = true
    let health = try await LanBridgeClient.fetchHealth(host: profile.lanHost, port: profile.port, useTLS: true, httpTransport: mock)
    #expect(health.pairingActive)
    let pairing = try await LanBridgeClient.pair(host: profile.lanHost, port: profile.port, useTLS: true, pairCode: "123456", deviceName: "Watch", deviceType: "watchos", devicePublicId: "uuid", httpTransport: mock)
    #expect(pairing.deviceId == "d")
    let client = LanBridgeClient(profile: profile, platform: "watchos", httpTransport: mock)
    #expect(try await client.fetchStatus().onlineDeviceCount == 1)
    #expect(try await client.setMode(.desk, deferPending: false) == .desk)
    #expect(try await client.fetchApprovals(status: "recent").first?.id == "a")
    #expect(try await client.decideApproval(id: "a", decision: .deny, reason: "no", rememberRule: true).id == "a")
    let rules = try await client.fetchRules()
    #expect(try await client.updateRules(rules) == rules)
    #expect(try await client.fetchConversations(limit: 3).first?.id == "c")
    #expect(try await client.fetchTranscript(conversationId: "c", afterEventId: "a&b", limit: 7).first?.id == "i")
    try await client.sendMessage(conversationId: "c", text: "hello")
    try await client.createConversation(prompt: "start", title: "Title")
    try await client.answerQuestion(id: "q", selectedOption: "A")
    #expect(try await client.fetchDevices().first?.id == "d")
    try await client.revokeDevice(deviceId: "d")
    #expect(try await client.issueWebSocketTicket().ticket == "short")
}

@Test func createConversationWithImages() async throws {
    let profile = testProfile
    let mock = MockHTTP { req in
        #expect(req.url?.path == "/api/v1/conversations")
        let body = try BridgeCoding.decoder().decode([String: JSONValue].self, from: req.httpBody ?? Data())
        #expect(body == [
            "prompt": .string(""),
            "images": .array([.string("/tmp/shot1.jpg"), .string("/tmp/shot2.png")])
        ])
        return (200, #"{"ok":true,"conversationId":"img-1"}"#)
    }
    let client = LanBridgeClient(profile: profile, platform: "ios", httpTransport: mock)
    let id = try await client.createConversation(prompt: "", images: ["/tmp/shot1.jpg", "/tmp/shot2.png"])
    #expect(id == "img-1")
}

@Test func statusErrorsNeverRetry() async throws {
    let cases: [(Int, String, BridgeClientError)] = [
        (401,"UNAUTHORIZED",.unauthorized), (403,"FORBIDDEN_NETWORK",.forbiddenNetwork),
        (409,"APPROVAL_ALREADY_RESOLVED",.approvalAlreadyResolved), (409,"OTHER",.invalidRequest("message")),
        (404,"APPROVAL_NOT_FOUND",.notFound("message")), (400,"BAD_INPUT",.invalidRequest("message")),
        (429,"PAIR_CODE_LOCKED",.pairError(code: "PAIR_CODE_LOCKED", message: "message")),
        (503,"AGENTAPI_UNAVAILABLE",.agentApiUnavailable("message"))
    ]
    for (status, code, expected) in cases {
        let mock = MockHTTP { _ in (status, #"{"error":{"code":"\#(code)","message":"message","details":{}}}"#) }
        let client = LanBridgeClient(profile: testProfile, httpTransport: mock)
        await #expect(throws: expected) { try await client.fetchStatus() }
        #expect(await mock.requests.count == 1)
        #expect(await client.activeEndpointHost() == testProfile.lanHost)
    }
}

@Test func lanFailoverAndUntrustedResponses() async throws {
    let mock = MockHTTP { request in
        if request.url?.host == testProfile.lanHost { throw URLError(.cannotConnectToHost) }
        return (200, #"{"approvals":[]}"#)
    }
    let client = LanBridgeClient(profile: testProfile, httpTransport: mock)
    _ = try await client.fetchApprovals()
    _ = try await client.fetchApprovals()
    #expect(await mock.requests.map { $0.url?.host } == ["mac.local", "100.64.0.1", "100.64.0.1"])
    #expect(await client.activeEndpointHost() == "100.64.0.1")
    for transport in [MockHTTP { _ in (200, "{}") }, MockHTTP { _ in throw BridgeClientError.certificatePinMismatch },
                      MockHTTP { _ in throw CancellationError() }] {
        let client = LanBridgeClient(profile: testProfile, httpTransport: transport)
        await #expect(throws: (any Error).self) { try await client.fetchStatus() }
        #expect(await transport.requests.count == 1)
    }
}

@Test func certificatePins() {
    let bytes = Data("abc".utf8)
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    #expect(CertificatePinningValidator.sha256Hex(of: bytes) == digest)
    #expect(CertificatePinningValidator.matches(derData: bytes, expectedFingerprint: digest.uppercased()))
    #expect(!CertificatePinningValidator.matches(derData: Data(), expectedFingerprint: digest))
    #expect(!CertificatePinningValidator.matches(derData: bytes, expectedFingerprint: ""))
}

@Test func scopedIPv6AndPinnedDowngrade() async throws {
    let mock = MockHTTP { _ in (200, #"{"approvals":[]}"#) }
    let scoped = "fe80::1%en0"
    let uri = try #require(PairingURI.parse("agyremote://pair?host=fe80%3A%3A1%25en0&port=18765&code=123456&fp=bridge"))
    #expect(uri.host == scoped)
    var profile = testProfile
    profile.lanHost = scoped
    let client = LanBridgeClient(profile: profile, httpTransport: mock)
    _ = try await client.fetchApprovals()
    let req = try #require(await mock.requests.first)
    #expect(req.url?.absoluteString == "http://[fe80::1%25en0]:18765/api/v1/approvals?status=pending")
    profile.tlsFingerprint = String(repeating: "a", count: 64)
    let pinned = LanBridgeClient(profile: profile, httpTransport: mock)
    await #expect(throws: BridgeClientError.certificatePinMismatch) { try await pinned.fetchApprovals() }
    await #expect(throws: BridgeClientError.certificatePinMismatch) {
        try await LanBridgeClient.pair(host: "mac.local", port: 18765, tlsFingerprint: "pin", pairCode: "123456",
                                       deviceName: "Watch", deviceType: "watchos", devicePublicId: "id", httpTransport: mock)
    }
    #expect(await mock.requests.count == 1)
}

