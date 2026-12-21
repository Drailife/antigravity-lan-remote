import Foundation

public actor LanBridgeClient {
    let profile: HostProfile
    let platform: String
    let http: any HTTPTransport
    let makeSocket: @Sendable () -> any WebSocketTransport
    let baseDelay: Double
    let heartbeatInterval: Double
    var endpoint: String
    var streamID: UUID?
    var continuation: AsyncStream<BridgeEventNotification>.Continuation?
    var connectionTask: Task<Void, Never>?
    var socket: (any WebSocketTransport)?
    var subscriptions: Set<String> = []

    public init(profile: HostProfile, platform: String = "ios", httpTransport: (any HTTPTransport)? = nil,
                wsTransportFactory: (@Sendable () -> any WebSocketTransport)? = nil,
                baseReconnectDelaySeconds: Double = 1.0, heartbeatIntervalSeconds: Double = 15.0) {
        self.profile = profile
        self.platform = platform
        endpoint = profile.lanHost
        http = httpTransport ?? SessionHTTP(pin: profile.tlsFingerprint)
        makeSocket = wsTransportFactory ?? { SessionWebSocket(pin: profile.tlsFingerprint) }
        baseDelay = min(30, max(0.001, baseReconnectDelaySeconds))
        heartbeatInterval = max(0.001, heartbeatIntervalSeconds)
    }

    public func activeEndpointHost() -> String { endpoint }

    private static func request(host: String, port: Int, scheme: String, path: [String],
                                query: [URLQueryItem] = []) throws -> URLRequest {
        guard validBridgeHost(host), (1...65535).contains(port) else { throw BridgeClientError.invalidURL }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        parts.port = port
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let segments = try path.map { segment in
            guard !segment.isEmpty, segment != ".", segment != "..",
                  let encoded = segment.addingPercentEncoding(withAllowedCharacters: allowed) else { throw BridgeClientError.invalidURL }
            return encoded
        }
        parts.percentEncodedPath = "/" + segments.joined(separator: "/")
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw BridgeClientError.invalidURL }
        var request = URLRequest(url: url)
        request.setValue("1", forHTTPHeaderField: "X-Protocol-Version")
        return request
    }

    private static func checkedData(_ request: URLRequest, using http: any HTTPTransport) async throws -> Data {
        let response: (Data, HTTPURLResponse)
        do { response = try await http.send(request) } catch { throw transportError(error) }
        guard (200..<300).contains(response.1.statusCode) else {
            throw BridgeClientError.response(status: response.1.statusCode, data: response.0)
        }
        return response.0
    }

    public static func fetchHealth(host: String, port: Int, useTLS: Bool = false, tlsFingerprint: String? = nil,
                                   httpTransport: (any HTTPTransport)? = nil) async throws -> BridgeHealth {
        if tlsFingerprint != nil && !useTLS { throw BridgeClientError.certificatePinMismatch }
        let req = try request(host: host, port: port, scheme: useTLS ? "https" : "http", path: ["api","v1","health"])
        let data = try await checkedData(req, using: httpTransport ?? SessionHTTP(pin: tlsFingerprint))
        return try BridgeCoding.decoder().decode(BridgeHealth.self, from: data)
    }

    public static func pair(host: String, port: Int, useTLS: Bool = false, tlsFingerprint: String? = nil,
                            pairCode: String, deviceName: String, deviceType: String, devicePublicId: String,
                            httpTransport: (any HTTPTransport)? = nil) async throws -> PairingResponse {
        if tlsFingerprint != nil && !useTLS { throw BridgeClientError.certificatePinMismatch }
        var req = try request(host: host, port: port, scheme: useTLS ? "https" : "http", path: ["api","v1","pair"])
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try BridgeCoding.encoder().encode(["pairCode": pairCode, "deviceName": deviceName,
                                                         "deviceType": deviceType, "devicePublicId": devicePublicId])
        let data = try await checkedData(req, using: httpTransport ?? SessionHTTP(pin: tlsFingerprint))
        return try BridgeCoding.decoder().decode(PairingResponse.self, from: data)
    }

    func authenticatedRequest(host: String, path: [String], query: [URLQueryItem] = [], webSocket: Bool = false) throws -> URLRequest {
        if profile.tlsFingerprint != nil && !profile.useTLS { throw BridgeClientError.certificatePinMismatch }
        let scheme = webSocket ? (profile.useTLS ? "wss" : "ws") : (profile.useTLS ? "https" : "http")
        var req = try Self.request(host: host, port: profile.port, scheme: scheme, path: path, query: query)
        req.setValue("Bearer " + profile.deviceToken, forHTTPHeaderField: "Authorization")
        req.setValue(platform, forHTTPHeaderField: "X-Client-Platform")
        if webSocket { req.setValue("agyremote.v1", forHTTPHeaderField: "Sec-WebSocket-Protocol") }
        return req
    }

    func fallback(after host: String) -> String? {
        guard host == profile.lanHost, let alternate = profile.tailscaleHost,
              !alternate.isEmpty, alternate != host else { return nil }
        return alternate
    }

    private func data(_ method: String, _ path: [String], query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        func send(to host: String) async throws -> Data {
            var req = try authenticatedRequest(host: host, path: ["api","v1"] + path, query: query)
            req.httpMethod = method
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            return try await Self.checkedData(req, using: http)
        }
        let first = endpoint
        do { return try await send(to: first) }
        catch {
            guard case BridgeClientError.network = error, let next = fallback(after: first) else { throw error }
            try Task.checkCancellation()
            let data = try await send(to: next)
            endpoint = next
            return data
        }
    }

    private func get<T: Decodable>(_ path: [String], query: [URLQueryItem] = []) async throws -> T {
        try await BridgeCoding.decoder().decode(T.self, from: data("GET", path, query: query))
    }

    private struct Mode: Decodable { let mode: RemoteMode }
    private struct Approvals: Decodable { let approvals: [ApprovalRequest] }
    private struct Decision: Decodable { let approval: ApprovalRequest }
    private struct Conversations: Decodable { let conversations: [ConversationSummary] }
    private struct Devices: Decodable { let devices: [DeviceInfo] }

    public func fetchStatus() async throws -> BridgeStatus { try await get(["status"]) }

    public func setMode(_ mode: RemoteMode, deferPending: Bool = true) async throws -> RemoteMode {
        let body: [String: JSONValue] = ["mode": .string(mode.rawValue), "deferPending": .bool(deferPending)]
        let result = try await data("PUT", ["mode"], body: BridgeCoding.encoder().encode(body))
        return try BridgeCoding.decoder().decode(Mode.self, from: result).mode
    }

    public func fetchApprovals(status: String = "pending") async throws -> [ApprovalRequest] {
        let result: Approvals = try await get(["approvals"], query: [.init(name: "status", value: status)])
        return result.approvals
    }

    public func decideApproval(id: String, decision: ApprovalDecision, reason: String? = nil,
                               rememberRule: Bool = false) async throws -> ApprovalRequest {
        var body: [String: JSONValue] = ["decision": .string(decision.rawValue), "rememberRule": .bool(rememberRule)]
        body["reason"] = reason.map(JSONValue.string)
        let result = try await data("POST", ["approvals", id, "decision"], body: BridgeCoding.encoder().encode(body))
        return try BridgeCoding.decoder().decode(Decision.self, from: result).approval
    }

    public func fetchRules() async throws -> ApprovalRules { try await get(["rules"]) }
    public func updateRules(_ rules: ApprovalRules) async throws -> ApprovalRules {
        let result = try await data("PUT", ["rules"], body: BridgeCoding.encoder().encode(rules))
        return try BridgeCoding.decoder().decode(ApprovalRules.self, from: result)
    }

    public func fetchNotificationSettings() async throws -> NotificationSettings { try await get(["notifications"]) }

    public func updateNotificationSettings(_ settings: NotificationSettings) async throws -> NotificationSettings {
        let result = try await data("PUT", ["notifications"], body: BridgeCoding.encoder().encode(settings))
        return try BridgeCoding.decoder().decode(NotificationSettings.self, from: result)
    }

    public func sendTestNotification() async throws -> NotificationTestResult {
        let result = try await data("POST", ["notifications", "test"], body: Data("{}".utf8))
        return try BridgeCoding.decoder().decode(NotificationTestResult.self, from: result)
    }

    public func fetchConversations(limit: Int = 20) async throws -> [ConversationSummary] {
        let result: Conversations = try await get(["conversations"], query: [.init(name: "limit", value: String(limit))])
        return result.conversations
    }

    public func fetchTranscript(conversationId: String, afterEventId: String? = nil, limit: Int = 50) async throws -> [TranscriptItem] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let afterEventId { query.append(.init(name: "afterEventId", value: afterEventId)) }
        let result: TranscriptDeltaPayload = try await get(["conversations", conversationId, "transcript"], query: query)
        return result.items
    }

    public func sendMessage(conversationId: String, text: String) async throws {
        _ = try await data("POST", ["conversations", conversationId, "messages"], body: BridgeCoding.encoder().encode(["text": text]))
    }

    public func createConversation(prompt: String, title: String? = nil) async throws {
        var body = ["prompt": prompt]
        body["title"] = title
        _ = try await data("POST", ["conversations"], body: BridgeCoding.encoder().encode(body))
    }

    public func answerQuestion(id: String, selectedOption: String?, freeText: String? = nil) async throws {
        var body: [String: String] = [:]
        body["selectedOption"] = selectedOption
        body["freeText"] = freeText
        _ = try await data("POST", ["questions", id, "answer"], body: BridgeCoding.encoder().encode(body))
    }

    public func fetchDevices() async throws -> [DeviceInfo] {
        let result: Devices = try await get(["devices"])
        return result.devices
    }

    public func revokeDevice(deviceId: String) async throws { _ = try await data("DELETE", ["devices", deviceId]) }

    public struct WebSocketTicket: Codable, Sendable, Equatable {
        public let ticket: String
        public let expiresAt: Date
    }

    public func issueWebSocketTicket() async throws -> WebSocketTicket {
        try await BridgeCoding.decoder().decode(WebSocketTicket.self, from: data("POST", ["ws-ticket"], body: Data("{}".utf8)))
    }
}
