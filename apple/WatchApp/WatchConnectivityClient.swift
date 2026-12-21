import Foundation
import Observation
import WatchConnectivity
import AntigravityRemoteShared

enum WatchTransportMode: String {
    case directLAN = "直连 LAN"
    case phoneRelay = "经 iPhone 转发"
    case offline = "离线"
}

@Observable
@MainActor
final class WatchConnectivityClient: NSObject {
    var isPhoneReachable = false
    var lastSyncError: String?

    private let store: ApprovalStore

    init(store: ApprovalStore) {
        self.store = store
        super.init()
    }

    var transportMode: WatchTransportMode {
        if case .connected = store.connectionState {
            return .directLAN
        }
        if isPhoneReachable {
            return .phoneRelay
        }
        return .offline
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Tries direct LAN first; if direct call fails (e.g. Watch Wi-Fi off), falls back to WCSession relay via iPhone.
    func decideWithFallback(
        approvalId: String,
        decision: ApprovalDecision,
        reason: String? = nil
    ) async -> Bool {
        if case .connected = store.connectionState {
            let directOk = await store.decide(
                approvalId: approvalId,
                decision: decision,
                reason: reason ?? "Decided on Apple Watch"
            )
            if directOk { return true }
        }

        return await relayToPhone(
            .relayApprovalDecision(
                approvalId: approvalId,
                decision: decision,
                reason: reason ?? "Decided on Apple Watch (Bluetooth relay)"
            )
        )
    }

    func sendMessageWithFallback(conversationId: String, text: String) async -> Bool {
        if case .connected = store.connectionState {
            let directOk = await store.sendMessage(conversationId: conversationId, text: text)
            if directOk { return true }
        }
        return await relayToPhone(.relaySendMessage(conversationId: conversationId, text: text))
    }

    func answerQuestionWithFallback(questionId: String, selectedOption: String?, freeText: String?) async -> Bool {
        if case .connected = store.connectionState {
            let directOk = await store.answerQuestion(
                id: questionId,
                selectedOption: selectedOption,
                freeText: freeText
            )
            if directOk { return true }
        }
        return await relayToPhone(
            .relayQuestionAnswer(questionId: questionId, selectedOption: selectedOption, freeText: freeText)
        )
    }

    private func relayToPhone(_ payload: WatchSyncPayload) async -> Bool {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            lastSyncError = "无法直连 Mac，且 iPhone 当前不可达。"
            return false
        }
        guard let dict = try? payload.toDictionary() else { return false }

        return await withCheckedContinuation { continuation in
            session.sendMessage(dict, replyHandler: { reply in
                let ok = (reply["ok"] as? Bool) ?? false
                continuation.resume(returning: ok)
            }, errorHandler: { error in
                Task { @MainActor in
                    self.lastSyncError = error.localizedDescription
                }
                continuation.resume(returning: false)
            })
        }
    }

    private func applyApplicationContext(_ context: [String: Any]) {
        guard !context.isEmpty else { return }
        do {
            let payload = try WatchSyncPayload.fromDictionary(context)
            switch payload {
            case let .syncHostProfile(profile):
                store.addAndConnect(profile: profile)
                lastSyncError = nil
            case let .clearHostProfile(bridgeId):
                if let bridgeId {
                    store.removeProfile(id: bridgeId)
                } else {
                    store.disconnect()
                }
            case .relayApprovalDecision, .relaySendMessage, .relayQuestionAnswer:
                break
            }
        } catch {
            lastSyncError = error.localizedDescription
        }
    }
}

extension WatchConnectivityClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        nonisolated(unsafe) let context = session.receivedApplicationContext
        let reachable = session.isReachable
        Task { @MainActor in
            self.isPhoneReachable = reachable
            if let error {
                self.lastSyncError = error.localizedDescription
            }
            self.applyApplicationContext(context)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isPhoneReachable = reachable
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveApplicationContext applicationContext: [String: Any]
    ) {
        nonisolated(unsafe) let context = applicationContext
        Task { @MainActor in
            self.applyApplicationContext(context)
        }
    }
}
