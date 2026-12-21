import Foundation

public enum BridgeCoding {
    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer()
            let text = try value.decode(String.self)
            for fractional in [true, false] {
                if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: fractional).parse(text) {
                    return date
                }
            }
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid ISO-8601 timestamp")
        }
        return decoder
    }

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
        }
        return encoder
    }
}

public enum JSONValue: Codable, Sendable, Equatable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let bool = try? container.decode(Bool.self) { self = .bool(bool) }
        else if let number = try? container.decode(Double.self) { self = .number(number) }
        else if let text = try? container.decode(String.self) { self = .string(text) }
        else if let array = try? container.decode([JSONValue].self) { self = .array(array) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var prettyPrinted: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "Invalid JSON number" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension PairingURI {
    public static func parse(_ raw: String) -> PairingURI? {
        guard let uri = URLComponents(string: raw), uri.scheme?.lowercased() == "agyremote",
              uri.host?.lowercased() == "pair", uri.user == nil, uri.password == nil,
              uri.port == nil, uri.path.isEmpty, uri.fragment == nil else { return nil }
        var fields: [String: String] = [:]
        for item in uri.queryItems ?? [] {
            guard let value = item.value, fields.updateValue(value, forKey: item.name) == nil else { return nil }
        }
        guard let host = fields["host"], validBridgeHost(host),
              let rawPort = fields["port"], let port = Int(rawPort), (1...65535).contains(port),
              let code = fields["code"], code.utf8.count == 6, code.utf8.allSatisfy({ (48...57).contains($0) }),
              let fingerprint = fields["fp"], !fingerprint.isEmpty else { return nil }
        if let pin = fields["tls"], !CertificatePinningValidator.validFingerprint(pin) { return nil }
        return .init(host: host, port: port, code: code, fingerprint: fingerprint, tlsFingerprint: fields["tls"])
    }
}

func validBridgeHost(_ host: String) -> Bool {
    let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
    if bare.contains(":") {
        var address = in6_addr()
        return inet_pton(AF_INET6, bare, &address) == 1
    }
    return !bare.isEmpty && bare == host && bare.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
    }
}

public enum WatchSyncPayload: Codable, Sendable, Equatable {
    case syncHostProfile(HostProfile)
    case clearHostProfile(bridgeId: String?)
    case relayApprovalDecision(approvalId: String, decision: ApprovalDecision, reason: String?)
    case relaySendMessage(conversationId: String, text: String)
    case relayQuestionAnswer(questionId: String, selectedOption: String?, freeText: String?)

    public func toDictionary() throws -> [String: Any] {
        ["payload": try PropertyListEncoder().encode(self)]
    }

    public static func fromDictionary(_ dict: [String: Any]) throws -> Self {
        guard let data = dict["payload"] as? Data else {
            throw BridgeClientError.invalidRequest("Missing WatchConnectivity payload")
        }
        return try PropertyListDecoder().decode(Self.self, from: data)
    }
}

public final class AppGroupSnapshotStore: Sendable {
    public static let defaultSuiteName = "group.com.antigravity.lanremote"
    private let suiteName: String
    private let key = "complicationSnapshot"

    public init(suiteName: String = defaultSuiteName) { self.suiteName = suiteName }

    public func save(_ snapshot: ComplicationSnapshot) {
        // A property list preserves Date precision across the two extension processes.
        if let data = try? PropertyListEncoder().encode(snapshot) {
            UserDefaults(suiteName: suiteName)?.set(data, forKey: key)
        }
    }

    public func load() -> ComplicationSnapshot? {
        guard let data = UserDefaults(suiteName: suiteName)?.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(ComplicationSnapshot.self, from: data)
    }
}
