import Foundation
import os
import Testing
@testable import AntigravityRemoteShared

private let statusBody = #"{"mode":"remote","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":0}"#

@Test func writesNeverReplayOnAnotherEndpoint() async throws {
    for method in ["POST", "PUT", "DELETE"] {
        let http = MockHTTP { _ in throw BridgeClientError.network("response lost") }
        let client = LanBridgeClient(profile: testProfile, httpTransport: http)
        await #expect(throws: BridgeClientError.network("response lost")) {
            switch method {
            case "POST": try await client.sendMessage(conversationId: "c", text: "once")
            case "PUT": _ = try await client.setMode(.desk)
            default: try await client.revokeDevice(deviceId: "d")
            }
        }
        #expect(await http.requests.map(\.httpMethod) == [method])
    }
}

@Test func gatewayResponsesAreTransientExceptAgentAPI() {
    for status in [502, 503, 504] {
        let detail = Data(#"{"error":{"code":"BAD_GATEWAY","message":"try later"}}"#.utf8)
        #expect(BridgeClientError.response(status: status, data: detail) == .network("try later"))
        let error = BridgeClientError.response(status: status, data: Data("<html>Unavailable</html>".utf8))
        guard case .network = error else {
            Issue.record("Expected transient gateway failure for \(status), received \(error)")
            continue
        }
    }
    let body = Data(#"{"error":{"code":"AGENTAPI_UNAVAILABLE","message":"no agent"}}"#.utf8)
    #expect(BridgeClientError.response(status: 503, data: body) == .agentApiUnavailable("no agent"))
}

private let lan = BridgeEndpoint(host: "mac.local", port: 18765, useTLS: false)
private let tail = BridgeEndpoint(host: "100.64.0.1", port: 18765, useTLS: false)
private let remote = BridgeEndpoint(host: "bridge.example", port: 443, useTLS: true, isRemote: true)

private func remoteProfile(_ preference: ConnectionPreference = .auto) -> HostProfile {
    var profile = testProfile
    profile.remoteEndpoint = RemoteEndpoint(host: remote.host)
    profile.connectionPreference = preference
    return profile
}

@Test func legacyAndRemoteProfileCoding() throws {
    let json = #"{"id":"b","hostName":"Mac","lanHost":"mac.local","tailscaleHost":"100.64.0.1","port":18765,"deviceId":"d","deviceToken":"token","useTLS":false}"#
    let legacy = try fixture(HostProfile.self, json)
    #expect(legacy == testProfile)
    #expect(legacy.remoteEndpoint == nil)
    #expect(legacy.connectionPreference == nil)
    #expect(legacy.effectiveConnectionPreference == .auto)
    var profile = remoteProfile(.remoteOnly)
    profile.remoteEndpoint = .init(host: remote.host, port: 8443, tlsFingerprint: "remote-pin")
    let data = try BridgeCoding.encoder().encode(profile)
    #expect(try BridgeCoding.decoder().decode(HostProfile.self, from: data) == profile)
}

@Test func preferredEndpointsAndInitialSelection() async {
    for (preference, expected) in [(ConnectionPreference.auto, [lan, tail, remote]),
                                   (.lanOnly, [lan, tail]),
                                   (.remoteFirst, [remote]), (.remoteOnly, [remote])] {
        let client = LanBridgeClient(profile: remoteProfile(preference))
        #expect(await client.orderedEndpoints() == expected)
        #expect(await client.activeEndpoint() == expected.first)
        #expect(await client.activeEndpointHost() == expected.first?.host)
    }
    var profile = remoteProfile(.remoteOnly)
    profile.remoteEndpoint?.host = ""
    #expect(await LanBridgeClient(profile: profile).orderedEndpoints() == [lan, tail])
    profile.tailscaleHost = profile.lanHost
    #expect(await LanBridgeClient(profile: profile).orderedEndpoints() == [lan])
    profile.tailscaleHost = ""
    profile.lanHost = ""
    let empty = LanBridgeClient(profile: profile)
    #expect(await empty.orderedEndpoints().isEmpty)
    #expect(await empty.activeEndpointHost() == "")
    profile.tailscaleHost = tail.host
    #expect(await LanBridgeClient(profile: profile).activeEndpoint() == tail)
    profile = remoteProfile()
    profile.useTLS = true
    profile.remoteEndpoint = .init(host: lan.host, port: lan.port)
    #expect(await LanBridgeClient(profile: profile).orderedEndpoints().count == 2)
}

@Test func productionTransportPinsFollowEndpoint() async throws {
    var profile = remoteProfile(.remoteFirst)
    profile.useTLS = true
    profile.tlsFingerprint = String(repeating: "a", count: 64)
    for pin in [nil, String(repeating: "b", count: 64)] {
        profile.remoteEndpoint?.tlsFingerprint = pin
        let client = LanBridgeClient(profile: profile)
        let endpoints = await client.orderedEndpoints()
        #expect(endpoints.map(\.host) == [remote.host, lan.host, tail.host])
        #expect(endpoints.map(\.tlsFingerprint) == [pin, profile.tlsFingerprint, profile.tlsFingerprint])
        for endpoint in endpoints {
            #expect(endpoint.useTLS)
            let http = try #require(await client.httpTransport(for: endpoint) as? SessionHTTP)
            let socket = try #require(await client.makeSocket(for: endpoint) as? SessionWebSocket)
            #expect(http.pin == endpoint.tlsFingerprint)
            #expect(await socket.pin == endpoint.tlsFingerprint)
        }
    }
}

@Test func getWalksEndpointsThenKeepsSuccessfulDestination() async throws {
    let http = MockHTTP { request in
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        if request.url?.host == lan.host { throw URLError(.cannotConnectToHost) }
        if request.url?.host == tail.host { return (504, "") }
        return (200, statusBody)
    }
    let client = LanBridgeClient(profile: remoteProfile(), httpTransport: http)
    _ = try await client.fetchStatus()
    _ = try await client.fetchStatus()
    #expect(await client.activeEndpoint() == remote)
    #expect(await http.requests.compactMap { $0.url?.absoluteString } == [
        "http://mac.local:18765/api/v1/status", "http://100.64.0.1:18765/api/v1/status",
        "https://bridge.example:443/api/v1/status", "https://bridge.example:443/api/v1/status"
    ])
}

@Test func remoteFirstNeverFallsBackToPlaintextOrRetriesTrustFailures() async throws {
    for preference in [ConnectionPreference.remoteFirst, .remoteOnly] {
        let http = MockHTTP { _ in throw BridgeClientError.network("down") }
        let client = LanBridgeClient(profile: remoteProfile(preference), httpTransport: http)
        await #expect(throws: BridgeClientError.network("down")) { try await client.fetchStatus() }
        #expect(await http.requests.map { $0.url?.scheme } == ["https"])
    }
    for failure in [BridgeClientError.certificatePinMismatch, .unauthorized, .forbiddenNetwork, .agentApiUnavailable("offline")] {
        let http = MockHTTP { _ in throw failure }
        var profile = remoteProfile(.remoteFirst)
        profile.useTLS = true
        let client = LanBridgeClient(profile: profile, httpTransport: http)
        await #expect(throws: failure) { try await client.fetchStatus() }
        #expect(await http.requests.count == 1)
    }
}

@Test func remoteStatusTestsOnlyTheSpecifiedHTTPSDeviceEndpoint() async throws {
    let http = MockHTTP { _ in (200, statusBody) }
    let status = try await LanBridgeClient.testRemoteStatus(endpoint: .init(host: remote.host, port: 8443),
                                                          deviceToken: "abc", platform: "watchos", httpTransport: http)
    #expect(status.bridgeId == "b")
    let req = try #require(await http.requests.first)
    #expect(req.url?.absoluteString == "https://bridge.example:8443/api/v1/status")
    #expect(req.httpMethod == "GET")
    #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
    #expect(req.value(forHTTPHeaderField: "X-Client-Platform") == "watchos")
    #expect(req.value(forHTTPHeaderField: "X-Protocol-Version") == "1")
    await #expect(throws: BridgeClientError.invalidURL) {
        try await LanBridgeClient.testRemoteStatus(endpoint: .init(host: ""), deviceToken: "abc", httpTransport: http)
    }
    #expect(await http.requests.count == 1)
}

@Test func socketCrossesPortsAndCyclesAfterTransientGateways() async throws {
    let sockets = [502, 504, 503].map { MockSocket(failure: .response(status: $0, data: Data())) } + [MockSocket()]
    let pool = SocketPool(sockets)
    let client = LanBridgeClient(profile: remoteProfile(), wsTransportFactory: { pool.next() },
                                 baseReconnectDelaySeconds: 0.001)
    let stream = await client.connectEvents()
    defer { withExtendedLifetime(stream) {} }
    try await eventually { await sockets[3].requests.count == 1 }
    let expected = ["ws://mac.local:18765/ws", "ws://100.64.0.1:18765/ws", "wss://bridge.example:443/ws", "ws://mac.local:18765/ws"]
    for (socket, url) in zip(sockets, expected) {
        let req = try #require(await socket.requests.first)
        #expect(req.url?.absoluteString == url)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        #expect(req.value(forHTTPHeaderField: "Sec-WebSocket-Protocol") == "agyremote.v1")
    }
    await client.disconnect()
}

@Test func remoteSocketRecoveryStaysOnTLSAndStopsOnFatalErrors() async throws {
    for failure in [BridgeClientError.certificatePinMismatch, .forbiddenNetwork, .unauthorized, .agentApiUnavailable("offline")] {
        let sockets = [MockSocket(failure: .network("down")), MockSocket(failure: failure)]
        let pool = SocketPool(sockets)
        let client = LanBridgeClient(profile: remoteProfile(.remoteFirst), wsTransportFactory: { pool.next() },
                                     baseReconnectDelaySeconds: 0.001)
        var events: [BridgeEventNotification] = []
        for await event in await client.connectEvents() { events.append(event) }
        #expect(events == [.connectionState(.connecting), .connectionState(.reconnecting(attempt: 1)), .connectionState(.disconnected)])
        for socket in sockets {
            #expect(await socket.requests.first?.url?.absoluteString == "wss://bridge.example:443/ws")
        }
    }
}

@Test func socketPromotesRemoteAfterBothLocalHandshakesFail() async throws {
    let sockets = [MockSocket(failure: .network("LAN")), MockSocket(failure: .network("VPN")), MockSocket()]
    let pool = SocketPool(sockets)
    let client = LanBridgeClient(profile: remoteProfile(), wsTransportFactory: { pool.next() })
    let stream = await client.connectEvents()
    defer { withExtendedLifetime(stream) {} }
    try await eventually { await client.activeEndpoint() == remote }
    #expect(await sockets[2].requests.first?.url?.absoluteString == "wss://bridge.example:443/ws")
    #expect(await client.activeEndpointHost() == remote.host)
    await client.disconnect()
}

@Test func noPlaintextRequestsWhenRemoteFirstHasNoTLSCandidate() async throws {
    var profile = testProfile
    profile.connectionPreference = .remoteFirst
    let http = MockHTTP { _ in (200, statusBody) }
    let socket = MockSocket(failure: .unauthorized)
    let client = LanBridgeClient(profile: profile, httpTransport: http, wsTransportFactory: { socket })
    #expect(await client.orderedEndpoints().isEmpty)
    #expect(await client.activeEndpoint() == lan)
    await #expect(throws: BridgeClientError.invalidURL) { try await client.fetchStatus() }
    for await _ in await client.connectEvents() {}
    #expect(await http.requests.isEmpty)
    #expect(await socket.requests.isEmpty)
}

@Test func getWrapsBackToLanWhenRemoteFailsInAutoMode() async throws {
    let lanOnline = OSAllocatedUnfairLock(initialState: false)
    let remoteOnline = OSAllocatedUnfairLock(initialState: true)
    let http = MockHTTP { req in
        switch req.url?.host {
        case lan.host where lanOnline.withLock { $0 }: return (200, statusBody)
        case remote.host where remoteOnline.withLock { $0 }: return (200, statusBody)
        default: throw URLError(.cannotConnectToHost)
        }
    }
    let client = LanBridgeClient(profile: remoteProfile(.auto), httpTransport: http)
    _ = try await client.fetchStatus()
    #expect(await client.activeEndpoint() == remote)
    lanOnline.withLock { $0 = true }
    remoteOnline.withLock { $0 = false }
    _ = try await client.fetchStatus()
    #expect(await client.activeEndpoint() == lan)
}
