import Foundation

public enum ConnectionState: Sendable, Equatable {
    case disconnected, connecting, connected(endpoint: String), reconnecting(attempt: Int)
}

public enum BridgeEventNotification: Sendable, Equatable {
    case connectionState(ConnectionState), event(ServerEvent)
}

public enum ServerEvent: Sendable, Equatable {
    case snapshot(SnapshotPayload)
    case approvalRequested(ApprovalRequest)
    case approvalResolved(ApprovalResolvedPayload)
    case conversationUpdated(ConversationSummary)
    case conversationDeleted(String)
    case transcriptDelta(TranscriptDeltaPayload)
    case taskStopped(TaskStoppedPayload)
    case modeChanged(RemoteMode)
    case questionRequested(RemoteQuestion)
    case questionAnswered(QuestionAnsweredPayload)
    case pong(serverTime: Date?)
    case unknown(type: String)

    private struct Envelope: Decodable {
        let seq: Int
        let timestamp: Date?
        let event: ServerEvent

        enum Keys: CodingKey { case type, seq, timestamp, payload }
        enum Fields: CodingKey { case mode, serverTime, conversationId }

        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: Keys.self)
            seq = try box.decode(Int.self, forKey: .seq)
            timestamp = try box.decodeIfPresent(Date.self, forKey: .timestamp)
            let type = try box.decode(String.self, forKey: .type)
            switch type {
            case "snapshot": event = .snapshot(try box.decode(SnapshotPayload.self, forKey: .payload))
            case "approval.requested": event = .approvalRequested(try box.decode(ApprovalRequest.self, forKey: .payload))
            case "approval.resolved": event = .approvalResolved(try box.decode(ApprovalResolvedPayload.self, forKey: .payload))
            case "conversation.updated": event = .conversationUpdated(try box.decode(ConversationSummary.self, forKey: .payload))
            case "conversation.deleted":
                let fields = try box.nestedContainer(keyedBy: Fields.self, forKey: .payload)
                event = .conversationDeleted(try fields.decode(String.self, forKey: .conversationId))
            case "transcript.delta": event = .transcriptDelta(try box.decode(TranscriptDeltaPayload.self, forKey: .payload))
            case "task.stopped": event = .taskStopped(try box.decode(TaskStoppedPayload.self, forKey: .payload))
            case "question.requested": event = .questionRequested(try box.decode(RemoteQuestion.self, forKey: .payload))
            case "question.answered": event = .questionAnswered(try box.decode(QuestionAnsweredPayload.self, forKey: .payload))
            case "mode.changed":
                let fields = try box.nestedContainer(keyedBy: Fields.self, forKey: .payload)
                event = .modeChanged(try fields.decode(RemoteMode.self, forKey: .mode))
            case "pong":
                let fields = try box.nestedContainer(keyedBy: Fields.self, forKey: .payload)
                event = .pong(serverTime: try fields.decodeIfPresent(Date.self, forKey: .serverTime))
            default: event = .unknown(type: type)
            }
        }
    }

    public static func decode(from data: Data) throws -> (seq: Int, timestamp: Date?, event: ServerEvent) {
        let envelope = try BridgeCoding.decoder().decode(Envelope.self, from: data)
        return (envelope.seq, envelope.timestamp, envelope.event)
    }
}

public enum ClientCommand: Sendable, Equatable {
    case ping, subscribe(conversationId: String), unsubscribe(conversationId: String)
    case approvalDecide(id: String, decision: ApprovalDecision, reason: String?)
    case questionAnswer(id: String, selectedOption: String?, freeText: String?)

    public func encodeData() throws -> Data {
        let type: String
        var payload: [String: String] = [:]
        switch self {
        case .ping: type = "ping"
        case .subscribe(let conversationId):
            type = "subscribe"
            payload["conversationId"] = conversationId
        case .unsubscribe(let conversationId):
            type = "unsubscribe"
            payload["conversationId"] = conversationId
        case let .approvalDecide(id, decision, reason):
            type = "approval.decide"
            payload = ["id": id, "decision": decision.rawValue]
            payload["reason"] = reason
        case let .questionAnswer(id, selectedOption, freeText):
            type = "question.answer"
            payload = ["id": id]
            payload["selectedOption"] = selectedOption
            payload["freeText"] = freeText
        }
        struct Envelope: Encodable { let type: String; let payload: [String: String] }
        return try BridgeCoding.encoder().encode(Envelope(type: type, payload: payload))
    }
}
