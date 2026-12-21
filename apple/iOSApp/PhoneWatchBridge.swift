import Foundation
import Observation
import WatchConnectivity
import AntigravityRemoteShared

@Observable
@MainActor
final class PhoneWatchBridge: NSObject {
    var isSupported: Bool { WCSession.isSupported() }
    var isPaired: Bool = false
    var isWatchAppInstalled: Bool = false
    var isReachable: Bool = false
    var lastSyncAt: Date?
    var lastSyncError: String?

    private let store: ApprovalStore

    init(store: ApprovalStore) {
        self.store = store
        super.init()
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func syncProfile(_ profile: HostProfile) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        do {
            let dict = try WatchSyncPayload.syncHostProfile(profile).toDictionary()
            try session.updateApplicationContext(dict)
            lastSyncAt = Date()
            lastSyncError = nil
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    func clearProfile() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        do {
            let dict = try WatchSyncPayload.clearHostProfile(bridgeId: nil).toDictionary()
            try session.updateApplicationContext(dict)
            lastSyncAt = Date()
            lastSyncError = nil
        } catch {
            lastSyncError = error.localizedDescription
        }
    }

    private func updateSessionState(isPaired: Bool, isWatchAppInstalled: Bool, isReachable: Bool) {
        self.isPaired = isPaired
        self.isWatchAppInstalled = isWatchAppInstalled
        self.isReachable = isReachable
    }

    private func handleRelayMessage(_ message: [String: Any]) async -> [String: Any] {
        do {
            let payload = try WatchSyncPayload.fromDictionary(message)
            switch payload {
            case let .relayApprovalDecision(approvalId, decision, reason):
                let ok = await store.decide(
                    approvalId: approvalId,
                    decision: decision,
                    reason: reason ?? "Relayed via iPhone from Apple Watch"
                )
                return ["ok": ok]
            case let .relaySendMessage(conversationId, text):
                let ok = await store.sendMessage(conversationId: conversationId, text: text)
                return ["ok": ok]
            case let .relayQuestionAnswer(questionId, selectedOption, freeText):
                let ok = await store.answerQuestion(
                    id: questionId,
                    selectedOption: selectedOption,
                    freeText: freeText
                )
                return ["ok": ok]
            case .syncHostProfile, .clearHostProfile:
                return ["ok": true]
            }
        } catch {
            return ["ok": false, "error": error.localizedDescription]
        }
    }
}

extension PhoneWatchBridge: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        let errorMessage = error?.localizedDescription
        Task { @MainActor in
            self.updateSessionState(
                isPaired: paired,
                isWatchAppInstalled: installed,
                isReachable: reachable
            )
            if let errorMessage {
                self.lastSyncError = errorMessage
            } else if let profile = self.store.activeProfile {
                self.syncProfile(profile)
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.updateSessionState(
                isPaired: paired,
                isWatchAppInstalled: installed,
                isReachable: reachable
            )
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let paired = session.isPaired
        let installed = session.isWatchAppInstalled
        let reachable = session.isReachable
        Task { @MainActor in
            self.updateSessionState(
                isPaired: paired,
                isWatchAppInstalled: installed,
                isReachable: reachable
            )
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        nonisolated(unsafe) let boxMessage = message
        nonisolated(unsafe) let boxReply = replyHandler
        Task { @MainActor in
            let response = await self.handleRelayMessage(boxMessage)
            boxReply(response)
        }
    }
}
