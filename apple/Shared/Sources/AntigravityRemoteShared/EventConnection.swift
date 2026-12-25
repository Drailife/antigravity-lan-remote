import Foundation

extension LanBridgeClient {
    public func connectEvents(historyMonths: Int = 0) -> AsyncStream<BridgeEventNotification> {
        let (stream, output) = AsyncStream<BridgeEventNotification>.makeStream()
        guard !Task.isCancelled else {
            output.finish()
            return stream
        }
        self.historyMonths = historyMonths
        let old = endStream()
        if let old { Task { await old.close() } }
        let id = UUID()
        streamID = id
        continuation = output
        output.onTermination = { [weak self] _ in Task { await self?.cancelStream(id: id) } }
        output.yield(.connectionState(.connecting))
        connectionTask = Task { await runStream(id: id, output: output) }
        return stream
    }

    private func endStream() -> (any WebSocketTransport)? {
        streamID = nil
        connectionTask?.cancel()
        connectionTask = nil
        continuation?.yield(.connectionState(.disconnected))
        continuation?.finish()
        continuation = nil
        let old = socket
        socket = nil
        return old
    }

    private func cancelStream(id: UUID) async {
        guard streamID == id else { return }
        let old = endStream()
        await old?.close()
    }

    public func disconnect() async {
        let old = endStream()
        subscriptions.removeAll()
        await old?.close()
    }

    static func reconnectDelay(base: Double, attempt: Int) -> Double {
        min(30, base * pow(2, Double(attempt - 1)))
    }

    private func runStream(id: UUID, output: AsyncStream<BridgeEventNotification>.Continuation) async {
        var current = endpoint
        var attempt = 0
        while streamID == id && !Task.isCancelled {
            let transport = makeSocket(for: current)
            var heartbeat: Task<Void, Never>?
            var opened = false
            do {
                let request = try authenticatedRequest(endpoint: current, path: ["ws"], webSocket: true)
                // Cancellation must also close a socket whose handshake is still suspended.
                try await withTaskCancellationHandler {
                    try await transport.connect(request: request)
                } onCancel: { Task { await transport.close() } }
                try Task.checkCancellation()
                opened = true
                endpoint = current
                socket = transport
                output.yield(.connectionState(.connected(endpoint: current.host)))
                for conversation in subscriptions.sorted() {
                    if subscriptions.contains(conversation) {
                        try await Self.send(.subscribe(conversationId: conversation), to: transport)
                    }
                }
                heartbeat = Task { [heartbeatInterval] in
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .seconds(heartbeatInterval))
                            try await Self.send(.ping, to: transport)
                        }
                    } catch {
                        if !Task.isCancelled { await transport.close() }
                    }
                }
                var lastSequence: Int?
                while !Task.isCancelled {
                    let text = try await transport.receive()
                    try Task.checkCancellation()
                    let envelope = try ServerEvent.decode(from: Data(text.utf8))
                    if let lastSequence, envelope.seq <= lastSequence { continue }
                    lastSequence = envelope.seq
                    attempt = 0
                    output.yield(.event(envelope.event))
                }
                throw CancellationError()
            } catch {
                heartbeat?.cancel()
                if streamID == id { socket = nil }
                await transport.close()
                guard streamID == id, !Task.isCancelled else { return }
                let failure = transportError(error)
                // Closing after a failed send wakes URLSession's receive with .cancelled.
                // An explicit disconnect already invalidated streamID above.
                if !(opened && failure is CancellationError) {
                    guard case BridgeClientError.network = failure, !(error is DecodingError) else { break }
                }
                if let next = fallback(after: current) {
                    current = next
                    if !opened { continue }
                } else {
                    current = orderedEndpoints().first ?? endpoint
                }
                attempt += 1
                output.yield(.connectionState(.reconnecting(attempt: attempt)))
                // Reconnect immediately on the first drop after a healthy open session
                // (e.g. returning from iOS background), keeping exponential backoff for retries.
                let delay = (opened && attempt == 1) ? 0.05 : Self.reconnectDelay(base: baseDelay, attempt: attempt)
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            }
        }
        if streamID == id { _ = endStream() }
    }

    private static func send(_ command: ClientCommand, to transport: any WebSocketTransport) async throws {
        try await transport.send(text: String(decoding: command.encodeData(), as: UTF8.self))
    }

    private func sendIfConnected(_ command: ClientCommand) async {
        guard let socket else { return }
        do { try await Self.send(command, to: socket) }
        catch { await socket.close() }
    }

    public func subscribe(conversationId: String) async {
        if subscriptions.insert(conversationId).inserted {
            await sendIfConnected(.subscribe(conversationId: conversationId))
        }
    }

    public func unsubscribe(conversationId: String) async {
        if subscriptions.remove(conversationId) != nil {
            await sendIfConnected(.unsubscribe(conversationId: conversationId))
        }
    }
}
