import Foundation
import Testing
import AntigravityRemoteShared

let whole = "2026-12-08T07:10:00Z"
let fractional = "2026-12-08T07:10:00.123Z"
let approvalJSON = #"{"id":"a","conversationId":"c","toolName":"shell","riskLevel":"high","summary":"summary","redactedPreview":"preview","args":{"flag":true},"status":"pending","createdAt":"2026-12-08T07:10:00Z","expiresAt":"2026-12-08T07:10:00.123Z"}"#
let conversationJSON = #"{"id":"c","title":"Title","runState":"running","pendingApprovalCount":1,"updatedAt":"2026-12-08T07:10:00Z"}"#
let itemJSON = #"{"id":"i","conversationId":"c","role":"tool","kind":"tool_result","text":"ok","timestamp":"2026-12-08T07:10:00Z"}"#
let questionJSON = #"{"id":"q","question":"Continue?","options":["Yes"],"allowFreeText":true,"status":"pending","createdAt":"2026-12-08T07:10:00Z","expiresAt":"2026-12-08T07:10:00.123Z"}"#
let rulesJSON = #"{"autoAllowReadOnly":true,"readOnlyTools":[],"allowCommandPatterns":[],"denyCommandPatterns":[],"highRiskPatterns":[],"projectOverrides":{"p":{"denyCommandPatterns":["x"]}}}"#
let testProfile = HostProfile(id: "b", hostName: "Mac", lanHost: "mac.local", tailscaleHost: "100.64.0.1",
                              port: 18765, deviceId: "d", deviceToken: "token", useTLS: false,
                              tlsFingerprint: nil, lastConnectedAt: nil)

func fixture<T: Codable & Equatable>(_ type: T.Type, _ json: String) throws -> T {
    let value = try BridgeCoding.decoder().decode(T.self, from: Data(json.utf8))
    let data = try BridgeCoding.encoder().encode(value)
    #expect(try BridgeCoding.decoder().decode(type, from: data) == value)
    return value
}

@Test func projectApprovalRulesRoundTripAllOptionalOverrides() throws {
    let overrides = try fixture(ProjectRuleOverride.self, """
        {"autoAllowReadOnly":false,"respectHostTurboMode":false,"autoApproveSafe":true,
         "readOnlyTools":[],"allowCommandPatterns":["^git"],"denyCommandPatterns":["^rm"],
         "highRiskPatterns":["^sudo"]}
        """)
    #expect(overrides == ProjectRuleOverride(
        autoAllowReadOnly: false, respectHostTurboMode: false, autoApproveSafe: true, readOnlyTools: [],
        allowCommandPatterns: ["^git"], denyCommandPatterns: ["^rm"], highRiskPatterns: ["^sudo"]
    ))
    let rules = try fixture(ApprovalRules.self, rulesJSON)
    #expect(rules.projectOverrides == ["p": ProjectRuleOverride(denyCommandPatterns: ["x"])])
    #expect(try fixture(ProjectRuleOverride.self, "{}") == ProjectRuleOverride())
}

@Test func wireModels() throws {
    let approval = try fixture(ApprovalRequest.self, approvalJSON)
    #expect(abs(approval.expiresAt.timeIntervalSince(approval.createdAt) - 0.123) < 0.000001)
    let encoded = String(decoding: try BridgeCoding.encoder().encode(approval), as: UTF8.self)
    #expect(encoded.contains(fractional))
    _ = try fixture(ConversationSummary.self, conversationJSON)
    _ = try fixture(TranscriptItem.self, itemJSON)
    _ = try fixture(RemoteQuestion.self, questionJSON)
    _ = try fixture(ApprovalRules.self, rulesJSON)
    _ = try fixture(BridgeStatus.self, #"{"mode":"desk","hostName":"Mac","bridgeId":"b","onlineDeviceCount":1,"pendingApprovalCount":0,"activeConversationCount":2}"#)
    _ = try fixture(BridgeHealth.self, #"{"bridgeId":"b","hostName":"Mac","protocolVersion":1,"remoteMode":"remote","pairingActive":false}"#)
    _ = try fixture(PairingResponse.self, #"{"bridgeId":"b","hostName":"Mac","deviceId":"d","deviceToken":"t"}"#)
    _ = try fixture(BridgeErrorEnvelope.self, #"{"error":{"code":"code","message":"message","details":{}}}"#)
    #expect(try fixture(DeviceInfo.self, #"{"deviceId":"d","deviceName":"Watch","deviceType":"watchos","online":true}"#).id == "d")
    _ = try fixture(ComplicationSnapshot.self, #"{"hostName":"Mac","mode":"desk","pendingApprovalCount":0,"runningConversationCount":0,"updatedAt":"2026-12-08T07:10:00Z"}"#)
    #expect(throws: (any Error).self) {
        try fixture(ApprovalRequest.self, approvalJSON.replacingOccurrences(of: whole, with: "yesterday"))
    }
}

@Test func eventEnvelopes() throws {
    let cases: [(String, String, ServerEvent)] = [
        ("snapshot", #"{"mode":"remote","hostName":"Mac","pendingApprovals":[],"conversations":[]}"#,
         .snapshot(.init(mode: .remote, hostName: "Mac", pendingApprovals: [], pendingQuestions: nil, conversations: [], connectedDevices: nil))),
        ("approval.requested", approvalJSON, .approvalRequested(try fixture(ApprovalRequest.self, approvalJSON))),
        ("approval.resolved", #"{"id":"a","status":"deferred_to_mac","decision":"ask"}"#, .approvalResolved(.init(id: "a", status: .deferredToMac, decision: .ask, resolvedBy: nil, resolvedAt: nil))),
        ("conversation.updated", conversationJSON, .conversationUpdated(try fixture(ConversationSummary.self, conversationJSON))),
        ("transcript.delta", #"{"conversationId":"c","items":[]}"#, .transcriptDelta(.init(conversationId: "c", items: []))),
        ("task.stopped", #"{"conversationId":"c"}"#, .taskStopped(.init(conversationId: "c", title: nil, terminationReason: nil, error: nil, summary: nil))),
        ("mode.changed", #"{"mode":"desk"}"#, .modeChanged(.desk)),
        ("question.requested", questionJSON, .questionRequested(try fixture(RemoteQuestion.self, questionJSON))),
        ("question.answered", #"{"id":"q","status":"answered","freeText":"Hi"}"#, .questionAnswered(.init(id: "q", status: "answered", selectedOption: nil, freeText: "Hi"))),
        ("pong", "{}", .pong(serverTime: nil)),
        ("future", "[]", .unknown(type: "future"))
    ]
    for (type, json, expected) in cases {
        let data = Data(#"{"seq":7,"timestamp":"\#(fractional)","type":"\#(type)","payload":\#(json)}"#.utf8)
        let envelope = try ServerEvent.decode(from: data)
        #expect(envelope.seq == 7)
        #expect(envelope.timestamp != nil)
        #expect(envelope.event == expected)
    }
}

@Test func commandPayloads() throws {
    let cases: [(ClientCommand, String, [String: String])] = [
        (.ping, "ping", [:]), (.subscribe(conversationId: "c"), "subscribe", ["conversationId":"c"]),
        (.unsubscribe(conversationId: "c"), "unsubscribe", ["conversationId":"c"]),
        (.approvalDecide(id: "a", decision: .deny, reason: nil), "approval.decide", ["id":"a","decision":"deny"]),
        (.questionAnswer(id: "q", selectedOption: "One", freeText: "hi"), "question.answer", ["id":"q","selectedOption":"One","freeText":"hi"])
    ]
    for (command, type, payload) in cases {
        let json = try #require(JSONSerialization.jsonObject(with: command.encodeData()) as? [String: Any])
        #expect(json["type"] as? String == type)
        #expect(json["payload"] as? [String: String] == payload)
    }
}

@Test func pairingAndWatchBridge() throws {
    let base = "agyremote://pair?host=192.168.1.2&port=18765&code=012345&fp=bridge"
    let pin = String(repeating: "ab", count: 32)
    #expect(PairingURI.parse(base)?.code == "012345")
    #expect(PairingURI.parse(base + "&tls=" + pin)?.tlsFingerprint == pin)
    for invalid in ["https://pair?host=h", base + "&code=999999", base + "&tls=bad",
                    base.replacingOccurrences(of: "012345", with: "１２３４５６"),
                    base.replacingOccurrences(of: "18765", with: "65536"),
                    base.replacingOccurrences(of: "192.168.1.2", with: "a%2Fb"), base.replacingOccurrences(of: "&fp=bridge", with: "")] {
        #expect(PairingURI.parse(invalid) == nil)
    }
    let messages: [WatchSyncPayload] = [.syncHostProfile(testProfile), .clearHostProfile(bridgeId: nil),
        .relayApprovalDecision(approvalId: "a", decision: .allow, reason: nil),
        .relaySendMessage(conversationId: "c", text: "Hi"), .relayQuestionAnswer(questionId: "q", selectedOption: nil, freeText: "Hi")]
    for message in messages {
        let dict = try message.toDictionary()
        #expect(PropertyListSerialization.propertyList(dict, isValidFor: .binary))
        #expect(try WatchSyncPayload.fromDictionary(dict) == message)
    }
    #expect(throws: (any Error).self) { try WatchSyncPayload.fromDictionary([:]) }
}

@Test func prettyJSON() throws {
    let value: JSONValue = .object(["b": .array([.bool(true), .number(2), .null]), "a": .string("text")])
    #expect(value.prettyPrinted.contains("\n"))
    #expect(try JSONDecoder().decode(JSONValue.self, from: Data(value.prettyPrinted.utf8)) == value)
}

@Test func payloadRoundTrips() throws {
    _ = try fixture(ApprovalResolvedPayload.self, #"{"id":"a","status":"expired","decision":"ask","resolvedBy":"d","resolvedAt":"2026-12-08T07:10:00Z"}"#)
    _ = try fixture(QuestionAnsweredPayload.self, #"{"id":"q","status":"answered","selectedOption":"A","freeText":"more"}"#)
    _ = try fixture(TaskStoppedPayload.self, #"{"conversationId":"c","title":"task","error":"failed","terminationReason":"error","summary":"result"}"#)
    _ = try fixture(TranscriptDeltaPayload.self, #"{"conversationId":"c","items":[\#(itemJSON)]}"#)
    _ = try fixture(SnapshotPayload.self, #"{"mode":"remote","hostName":"Mac","pendingApprovals":[\#(approvalJSON)],"pendingQuestions":[\#(questionJSON)],"conversations":[\#(conversationJSON)],"connectedDevices":[]}"#)
    let profile = try fixture(HostProfile.self, #"{"id":"b","hostName":"Mac","lanHost":"mac.local","port":18765,"deviceId":"d","deviceToken":"t","useTLS":true,"lastConnectedAt":"2026-12-08T07:10:00.123Z"}"#)
    #expect(try WatchSyncPayload.fromDictionary(WatchSyncPayload.syncHostProfile(profile).toDictionary()) == .syncHostProfile(profile))
    let data = Data(#"{"type":"pong","seq":1,"payload":{"serverTime":"2026-12-08T07:10:00.123Z"}}"#.utf8)
    #expect(try ServerEvent.decode(from: data).event == .pong(serverTime: profile.lastConnectedAt))
    #expect(throws: (any Error).self) {
        try ServerEvent.decode(from: Data(#"{"type":"mode.changed","seq":1,"payload":{"mode":"invalid"}}"#.utf8))
    }
}


@Test func desktopAvailabilityRemainsUnknownForOlderBridge() throws {
    let status = BridgeStatus(mode: .remote, hostName: "Windows", bridgeId: "b", onlineDeviceCount: 1, pendingApprovalCount: 0, activeConversationCount: 0)
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(status)) as? [String: Any])
    json.removeValue(forKey: "codexDesktopAvailable")
    let unknown = try JSONDecoder().decode(BridgeStatus.self, from: JSONSerialization.data(withJSONObject: json))
    #expect(unknown.codexDesktopAvailable == nil)
    for available in [false, true] {
        json["codexDesktopAvailable"] = available
        let decoded = try JSONDecoder().decode(BridgeStatus.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(decoded.codexDesktopAvailable == available)
    }
}

@Test func quotaGroupsDoNotFallBackAcrossProviders() {
    let usage = QuotaUsage(available: true, groups: [
        QuotaGroup(name: "Gemini", buckets: []),
        QuotaGroup(name: "Codex", buckets: [])
    ])
    #expect(usage.groups(for: .deepseek).isEmpty)
    #expect(usage.groups(for: .codex).map(\.name) == ["Codex"])
    #expect(usage.groups(for: .antigravity).map(\.name) == ["Gemini"])
}
