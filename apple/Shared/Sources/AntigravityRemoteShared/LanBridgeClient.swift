import Foundation

func historyStart(_ months: Int, now: Date = Date()) -> Date? {
    guard months > 0 else { return nil }
    return Calendar(identifier: .gregorian).date(byAdding: .month, value: -months, to: now)
}

public actor LanBridgeClient {
    var historyMonths = 0
    let profile: HostProfile
    let platform: String
    private let injectedHTTP: (any HTTPTransport)?
    private let socketFactory: (@Sendable () -> any WebSocketTransport)?
    private var sessions: [String?: SessionHTTP] = [:]
    private let endpoints: [BridgeEndpoint]
    let baseDelay: Double
    let heartbeatInterval: Double
    var endpoint: BridgeEndpoint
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
        endpoints = Self.candidates(for: profile)
        endpoint = endpoints.first ?? BridgeEndpoint(host: profile.lanHost, port: profile.port,
                                                     useTLS: profile.useTLS, tlsFingerprint: profile.tlsFingerprint)
        injectedHTTP = httpTransport
        socketFactory = wsTransportFactory
        baseDelay = min(30, max(0.001, baseReconnectDelaySeconds))
        heartbeatInterval = max(0.001, heartbeatIntervalSeconds)
    }

    private static func candidates(for profile: HostProfile) -> [BridgeEndpoint] {
        var hosts = [profile.lanHost]
        if let tail = profile.tailscaleHost, tail != profile.lanHost { hosts.append(tail) }
        var local = hosts.filter { !$0.isEmpty }.map {
            BridgeEndpoint(host: $0, port: profile.port, useTLS: profile.useTLS,
                           tlsFingerprint: profile.tlsFingerprint)
        }
        let remote = profile.remoteEndpoint.flatMap { value -> BridgeEndpoint? in
            guard !value.host.isEmpty else { return nil }
            return BridgeEndpoint(host: value.host, port: value.port, useTLS: true,
                                  tlsFingerprint: value.tlsFingerprint, isRemote: true)
        }
        switch profile.effectiveConnectionPreference {
        case .lanOnly:
            return local
        case .remoteOnly:
            return remote.map { [$0] } ?? local
        case .remoteFirst:
            return [remote].compactMap { $0 } + local.filter(\.useTLS)
        case .auto:
            if let remote, !local.contains(where: { $0.host == remote.host && $0.port == remote.port && $0.useTLS }) {
                local.append(remote)
            }
            return local
        }
    }

    public func orderedEndpoints() -> [BridgeEndpoint] { endpoints }
    public func activeEndpointHost() -> String { endpoint.host }
    public func activeEndpoint() -> BridgeEndpoint { endpoint }
    public func isUsingRemoteTLS() -> Bool { endpoint.isRemote && endpoint.useTLS }

    func httpTransport(for endpoint: BridgeEndpoint) -> any HTTPTransport {
        if let injectedHTTP { return injectedHTTP }
        let pin = endpoint.tlsFingerprint
        if let cached = sessions[pin] { return cached }
        let session = SessionHTTP(pin: pin)
        sessions[pin] = session
        return session
    }

    func makeSocket(for endpoint: BridgeEndpoint) -> any WebSocketTransport {
        // Each handshake needs its own socket so cancellation cannot close a newer connection.
        socketFactory?() ?? SessionWebSocket(pin: endpoint.tlsFingerprint)
    }

    private static func request(host: String, port: Int, scheme: String, path: [String],
                                query: [URLQueryItem] = []) throws -> URLRequest {
        guard validBridgeHost(host), (1...65535).contains(port) else { throw BridgeClientError.invalidURL }
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        parts.port = port
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:"))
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

    public static func testRemoteStatus(endpoint: RemoteEndpoint, deviceToken: String, platform: String = "ios",
                                        httpTransport: (any HTTPTransport)? = nil) async throws -> BridgeStatus {
        var req = try request(host: endpoint.host, port: endpoint.port, scheme: "https", path: ["api", "v1", "status"])
        req.setValue("Bearer " + deviceToken, forHTTPHeaderField: "Authorization")
        req.setValue(platform, forHTTPHeaderField: "X-Client-Platform")
        let data = try await checkedData(req, using: httpTransport ?? SessionHTTP(pin: endpoint.tlsFingerprint))
        return try BridgeCoding.decoder().decode(BridgeStatus.self, from: data)
    }

    func authenticatedRequest(endpoint: BridgeEndpoint, path: [String], query: [URLQueryItem] = [],
                              webSocket: Bool = false) throws -> URLRequest {
        if endpoint.tlsFingerprint != nil && !endpoint.useTLS { throw BridgeClientError.certificatePinMismatch }
        guard !endpoints.isEmpty else { throw BridgeClientError.invalidURL }
        let scheme = webSocket ? (endpoint.useTLS ? "wss" : "ws") : (endpoint.useTLS ? "https" : "http")
        var req = try Self.request(host: endpoint.host, port: endpoint.port, scheme: scheme, path: path, query: query)
        req.setValue("Bearer " + profile.deviceToken, forHTTPHeaderField: "Authorization")
        req.setValue(platform, forHTTPHeaderField: "X-Client-Platform")
        req.setValue("deepseek,claude", forHTTPHeaderField: "X-Client-Capabilities")
        if (webSocket || path == ["api", "v1", "conversations"]), let since = historyStart(historyMonths) {
            req.setValue(String(Int(since.timeIntervalSince1970 * 1000)), forHTTPHeaderField: "X-Conversation-Since")
        }
        if webSocket { req.setValue("agyremote.v1", forHTTPHeaderField: "Sec-WebSocket-Protocol") }
        return req
    }

    func fallback(after current: BridgeEndpoint) -> BridgeEndpoint? {
        guard let index = endpoints.firstIndex(of: current), index + 1 < endpoints.count else { return nil }
        return endpoints[index + 1]
    }

    private func data(_ method: String, _ path: [String], query: [URLQueryItem] = [], body: Data? = nil) async throws -> Data {
        let first = endpoint
        let attempts: [BridgeEndpoint]
        if method == "GET", let start = endpoints.firstIndex(of: first) {
            attempts = Array(endpoints[start...]) + Array(endpoints[..<start])
        } else {
            attempts = [first]
        }
        var index = 0
        while true {
            let current = attempts[index]
            var req = try authenticatedRequest(endpoint: current, path: ["api","v1"] + path, query: query)
            req.httpMethod = method
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            do {
                let result = try await Self.checkedData(req, using: httpTransport(for: current))
                if current != first { endpoint = current }
                return result
            } catch {
                guard method == "GET", case BridgeClientError.network = error,
                      index + 1 < attempts.count else { throw error }
                try Task.checkCancellation()
                index += 1
            }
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
    private struct WorkspacesResponse: Decodable { let workspaces: [WorkspaceFolder] }

    public func fetchStatus() async throws -> BridgeStatus { try await get(["status"]) }
    public func fetchAuthenticatedHealth() async throws -> BridgeHealth { try await get(["health"]) }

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
        try await putRules(rules)
    }

    public func updateRulesPatch(_ patch: ApprovalRulesPatch) async throws -> ApprovalRules {
        try await putRules(patch)
    }

    private func putRules(_ update: some Encodable) async throws -> ApprovalRules {
        let result = try await data("PUT", ["rules"], body: BridgeCoding.encoder().encode(update))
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

    public func fetchTranscript(conversationId: String, afterEventId: String? = nil, beforeEventId: String? = nil, limit: Int = 50) async throws -> [TranscriptItem] {
        var query = [URLQueryItem(name: "limit", value: String(limit))]
        if let beforeEventId { query.append(.init(name: "beforeEventId", value: beforeEventId)) }
        if let afterEventId { query.append(.init(name: "afterEventId", value: afterEventId)) }
        let result: TranscriptDeltaPayload = try await get(["conversations", conversationId, "transcript"], query: query)
        return result.items
    }

    public func sendMessage(conversationId: String, text: String, model: String? = nil, images: [String]? = nil, delivery: FollowupMode? = nil, expectedTurnId: String? = nil, permissionMode: String? = nil) async throws {
        var body: [String: JSONValue] = ["text": .string(text)]
        if let model, !model.isEmpty { body["model"] = .string(model) }
        if let images, !images.isEmpty { body["images"] = .array(images.map(JSONValue.string)) }
        if let expectedTurnId { body["expectedTurnId"] = .string(expectedTurnId) }
        if let delivery { body["delivery"] = .string(delivery.rawValue) }
        if let permissionMode, !permissionMode.isEmpty { body["permissionMode"] = .string(permissionMode) }
        _ = try await data("POST", ["conversations", conversationId, delivery == nil ? "messages" : "followup"], body: BridgeCoding.encoder().encode(body))
    }

    public func openDesktopSession(id: String, fork: Bool, turnId: String? = nil) async throws -> ConversationSummary {
        var request = ["action": fork ? "fork" : "resume"]
        if let turnId {
            guard fork, !turnId.isEmpty else { throw BridgeClientError.invalidRequest("无效的分支轮次") }
            request = ["action": "forkAt", "turnId": turnId]
        }
        let body = try BridgeCoding.encoder().encode(request)
        let response = try await data("POST", ["conversations", id, "desktop-session"], body: body)
        let result = try BridgeCoding.decoder().decode(ConversationSummary.self, from: response)
        guard result.codexDesktop == true, result.id.hasPrefix("codex:"), (result.id != id) == fork else {
            throw BridgeClientError.invalidRequest("目标会话不匹配，请刷新会话列表")
        }
        return result
    }

    public func fetchCodexProjects() async throws -> [CodexProject] {
        struct Response: Decodable { let projects: [CodexProject] }
        let response: Response = try await get(["codex-projects"])
        return response.projects
    }

    @discardableResult
    public func createConversation(prompt: String, title: String? = nil, provider: AgentProvider? = nil,
                                   cwd: String? = nil, sandbox: String? = nil,
                                   model: String? = nil, target: String? = nil,
                                   codexProject: String? = nil,
                                   images: [String]? = nil) async throws -> String? {
        struct Created: Decodable { let conversationId: String? }
        var body: [String: JSONValue] = ["prompt": .string(prompt)]
        if let title { body["title"] = .string(title) }
        if let provider { body["provider"] = .string(provider.rawValue) }
        if let cwd { body["cwd"] = .string(cwd) }
        if let codexProject { body["codexProject"] = .string(codexProject) }
        if let sandbox { body["sandbox"] = .string(sandbox) }
        if let model, !model.isEmpty { body["model"] = .string(model) }
        if let target, !target.isEmpty { body["target"] = .string(target) }
        if let images, !images.isEmpty { body["images"] = .array(images.map(JSONValue.string)) }
        let response = try await data("POST", ["conversations"], body: BridgeCoding.encoder().encode(body))
        return try BridgeCoding.decoder().decode(Created.self, from: response).conversationId
    }

    public func fetchUsage(refresh: Bool = false) async throws -> QuotaUsage {
        try await get(["usage"], query: refresh ? [.init(name: "refresh", value: "1")] : [])
    }

    public func fetchModels(refresh: Bool = false) async throws -> AvailableModels {
        try await get(["models"], query: refresh ? [.init(name: "refresh", value: "1")] : [])
    }

    private struct SkillsResponse: Decodable { let skills: [SkillOption] }

    public func fetchWorkspaces() async throws -> [WorkspaceFolder] {
        let result: WorkspacesResponse = try await get(["workspaces"])
        return result.workspaces
    }

    public func fetchSkills(provider: AgentProvider, refresh: Bool = false) async throws -> [SkillOption] {
        var query = [URLQueryItem(name: "provider", value: provider.rawValue)]
        if refresh { query.append(.init(name: "refresh", value: "1")) }
        let result: SkillsResponse = try await get(["skills"], query: query)
        var seen = Set<String>()
        return result.skills.filter { $0.provider == provider.rawValue && seen.insert($0.name).inserted }
    }

    public struct UploadedMedia: Codable, Sendable, Equatable {
        public let ok: Bool
        public let path: String
        public let mimeType: String
        public let size: Int
    }

    public func fetchMedia(path: String, thumbnail: Bool = false) async throws -> Data {
        var query = [URLQueryItem(name: "path", value: path)]
        if thumbnail { query.append(.init(name: "variant", value: "thumb")) }
        return try await data("GET", ["media"], query: query)
    }

    public func uploadMedia(data imageData: Data, mimeType: String = "image/jpeg", conversationId: String? = nil) async throws -> UploadedMedia {
        var body: [String: String] = [
            "mimeType": mimeType,
            "dataBase64": imageData.base64EncodedString(),
        ]
        if let conversationId, !conversationId.isEmpty {
            body["conversationId"] = conversationId
        }
        let response = try await data("POST", ["media", "upload"], body: BridgeCoding.encoder().encode(body))
        return try BridgeCoding.decoder().decode(UploadedMedia.self, from: response)
    }

    public func cancelConversation(id: String, expectedTurnId: String? = nil) async throws {
        let body = expectedTurnId.map { ["expectedTurnId": $0] } ?? [:]
        _ = try await data("POST", ["conversations", id, "cancel"], body: BridgeCoding.encoder().encode(body))
    }

    public func deleteConversation(id: String) async throws {
        _ = try await data("DELETE", ["conversations", id], query: [.init(name: "confirm", value: "true")])
    }

    public func archiveConversation(id: String) async throws {
        _ = try await data("POST", ["conversations", id, "archive"], body: Data("{}".utf8))
    }

    public func renameConversation(id: String, title: String) async throws {
        let body = try BridgeCoding.encoder().encode(["title": title])
        _ = try await data("POST", ["conversations", id, "rename"], body: body)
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

    public func fetchProjectFiles(path: String) async throws -> ProjectDirectoryListing {
        try await get(["files", "list"], query: [.init(name: "path", value: path)])
    }

    public func readProjectTextFile(path: String) async throws -> ProjectTextFile {
        try await get(["files", "read"], query: [.init(name: "path", value: path)])
    }

    public func fetchGitLog(path: String, limit: Int = 30, skip: Int = 0) async throws -> GitLogResponse {
        try await get(["git", "log"], query: [
            .init(name: "path", value: path),
            .init(name: "limit", value: String(limit)),
            .init(name: "skip", value: String(skip))
        ])
    }

    public func fetchGitCommitDetail(path: String, hash: String) async throws -> GitCommitDetail {
        try await get(["git", "commit"], query: [
            .init(name: "path", value: path),
            .init(name: "hash", value: hash)
        ])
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
