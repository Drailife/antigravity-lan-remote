import Foundation
import Testing
@testable import AntigravityRemoteShared

actor MockSocket: WebSocketTransport {
    let incoming = AsyncThrowingStream<String, any Error>.makeStream()
    private(set) var requests: [URLRequest] = []
    private(set) var commands: [String] = []
    private(set) var closed = false
    let failure: BridgeClientError?
    init(failure: BridgeClientError? = nil) { self.failure = failure }
    func connect(request: URLRequest) async throws {
        requests.append(request)
        if let failure { throw failure }
    }
    func send(text: String) async throws { commands.append(text) }
    func receive() async throws -> String {
        var iterator = incoming.stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw URLError(.networkConnectionLost) }
        return value
    }
    func close() async {
        closed = true
        incoming.continuation.finish()
    }
    func hasCommand(_ type: String) -> Bool {
        commands.contains { text in
            let json = try? JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
            return json?["type"] == .string(type) && (type == "ping" || json?["payload"] == .object(["conversationId":.string("c")]))
        }
    }
}

func eventually(isolation: isolated (any Actor)? = #isolation, _ check: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !(await check()) {
        if ContinuousClock.now >= deadline { throw URLError(.timedOut) }
        try await Task.sleep(for: .milliseconds(2))
    }
}

@Test func reconnectHeartbeatAndStreaming() async throws {
    let sockets = [MockSocket(failure: .network("offline")), MockSocket(), MockSocket()]
    let pool = SocketPool(sockets)
    let client = LanBridgeClient(profile: testProfile, wsTransportFactory: { pool.next() },
                                 baseReconnectDelaySeconds: 0.02, heartbeatIntervalSeconds: 0.015)
    let stream = await client.connectEvents()
    let collector = Task { var states: [BridgeEventNotification] = []; for await state in stream { states.append(state) }; return states }
    await client.subscribe(conversationId: "c")
    try await eventually { await sockets[1].hasCommand("subscribe") }
    try await eventually { await sockets[1].hasCommand("ping") }
    sockets[1].incoming.continuation.yield(#"{"type":"mode.changed","seq":2,"payload":{"mode":"desk"}}"#)
    sockets[1].incoming.continuation.yield(#"{"type":"mode.changed","seq":2,"payload":{"mode":"desk"}}"#)
    sockets[1].incoming.continuation.finish(throwing: URLError(.networkConnectionLost))
    try await eventually { await sockets[2].hasCommand("subscribe") }
    await client.unsubscribe(conversationId: "c")
    #expect(await sockets[2].hasCommand("unsubscribe"))
    await client.disconnect()
    let events = await collector.value
    #expect(events.contains(.connectionState(.reconnecting(attempt: 1))))
    #expect(events.filter { $0 == .event(.modeChanged(.desk)) }.count == 1)
    #expect(events.last == .connectionState(.disconnected))
    #expect(await sockets[1].requests.first?.url?.absoluteString == "ws://100.64.0.1:18765/ws")
    #expect(await sockets[0].requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer token")
    #expect(await sockets[2].closed)
}

@Test func terminatingEventConsumerRetainsSubscriptionsUntilExplicitDisconnect() async throws {
    let sockets = [MockSocket(), MockSocket(), MockSocket()]
    let pool = SocketPool(sockets)
    let client = LanBridgeClient(profile: testProfile, wsTransportFactory: { pool.next() })
    let first = await client.connectEvents()
    let consumer = Task { for await _ in first {} }
    await client.subscribe(conversationId: "c")
    try await eventually { await sockets[0].hasCommand("subscribe") }

    consumer.cancel()
    await consumer.value
    try await eventually { await sockets[0].closed }
    let replacement = await client.connectEvents()
    defer { withExtendedLifetime(replacement) {} }
    try await eventually { await sockets[1].hasCommand("subscribe") }

    await client.disconnect()
    let afterDisconnect = await client.connectEvents()
    defer { withExtendedLifetime(afterDisconnect) {} }
    try await eventually { await !sockets[2].requests.isEmpty }
    #expect(await client.subscriptions.isEmpty)
    #expect(await !sockets[2].hasCommand("subscribe"))
    await client.disconnect()
}

@Test func cancelledConnectionRequestLeavesActiveEventStreamOpen() async throws {
    let socket = MockSocket()
    let pool = SocketPool([socket])
    let client = LanBridgeClient(profile: testProfile, wsTransportFactory: { pool.next() })
    let active = await client.connectEvents()
    defer { withExtendedLifetime(active) {} }
    try await eventually { await !socket.requests.isEmpty }
    let gate = AsyncStream<Void>.makeStream()
    defer { gate.continuation.finish() }
    let stale = Task {
        for await _ in gate.stream { break }
        return await client.connectEvents()
    }
    stale.cancel()
    let rejected = await stale.value
    var iterator = rejected.makeAsyncIterator()
    #expect(await iterator.next() == nil)
    await client.subscribe(conversationId: "c")
    #expect(await socket.hasCommand("subscribe"))
    await client.disconnect()
}

import os

final class SocketPool: Sendable {
    private let sockets: OSAllocatedUnfairLock<[MockSocket]>
    init(_ sockets: [MockSocket]) { self.sockets = .init(initialState: sockets) }
    func next() -> MockSocket { sockets.withLock { $0.isEmpty ? MockSocket(failure: .unauthorized) : $0.removeFirst() } }
}

@Test func rejectedSocketStopsAndBackoffCaps() async throws {
    let socket = MockSocket(failure: .unauthorized)
    let client = LanBridgeClient(profile: testProfile, wsTransportFactory: { socket })
    let stream = await client.connectEvents()
    try await eventually { await socket.closed }
    #expect(await socket.requests.count == 1)
    var events: [BridgeEventNotification] = []
    for await event in stream { events.append(event) }
    #expect(events == [.connectionState(.connecting), .connectionState(.disconnected)])
    #expect((1...8).map { LanBridgeClient.reconnectDelay(base: 1, attempt: $0) } == [1,2,4,8,16,30,30,30])
}

private actor BrokenHeartbeat: WebSocketTransport {
    let input = AsyncThrowingStream<String, any Error>.makeStream()
    func connect(request: URLRequest) async throws {}
    func send(text: String) async throws { throw URLError(.networkConnectionLost) }
    func receive() async throws -> String {
        for try await text in input.stream { return text }
        throw URLError(.cancelled)
    }
    func close() async { input.continuation.finish(throwing: URLError(.cancelled)) }
}

@Test func failedHeartbeatRestartsAClosedReceive() async throws {
    let first = BrokenHeartbeat()
    let second = MockSocket()
    let count = OSAllocatedUnfairLock(initialState: 0)
    let client = LanBridgeClient(profile: testProfile, wsTransportFactory: {
        let attempt = count.withLock { $0 += 1; return $0 }
        if attempt == 1 { return first }
        return second
    }, baseReconnectDelaySeconds: 0.001, heartbeatIntervalSeconds: 0.005)
    let stream = await client.connectEvents()
    defer { withExtendedLifetime(stream) {} }
    try await eventually { await second.hasCommand("ping") }
    await client.disconnect()
}

