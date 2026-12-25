import Foundation
import UserNotifications
import AntigravityRemoteShared

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let approvalCategoryId = "AGY_APPROVAL_CATEGORY"
    static let approveActionId = "APPROVE_ACTION"
    static let denyActionId = "DENY_ACTION"
    static let deferActionId = "DEFER_ACTION"

    private let store: ApprovalStore
    var onOpenApprovalsTab: (@MainActor (String?) -> Void)?
    var onOpenConversation: (@MainActor (String, String?) -> Void)?

    init(store: ApprovalStore) {
        self.store = store
        super.init()
    }

    func clearApprovalNotification(approvalId: String) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(approvalId)"])
    }

    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let approve = UNNotificationAction(
            identifier: Self.approveActionId,
            title: "Approve",
            options: []
        )
        let deny = UNNotificationAction(
            identifier: Self.denyActionId,
            title: "Deny",
            options: [.destructive]
        )
        let deferToMac = UNNotificationAction(
            identifier: Self.deferActionId,
            title: "回电脑审",
            options: []
        )

        let category = UNNotificationCategory(
            identifier: Self.approvalCategoryId,
            actions: [approve, deny, deferToMac],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([category])

        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func scheduleApprovalNotification(_ approval: ApprovalRequest) {
        let content = UNMutableNotificationContent()
        content.title = "[\(approval.riskLevel.rawValue.uppercased())] \(approval.toolName)"
        content.subtitle = approval.conversationTitle ?? "Antigravity Tool Approval"
        content.body = approval.redactedPreview
        content.sound = .default
        content.categoryIdentifier = Self.approvalCategoryId
        content.userInfo = notificationUserInfo(idKey: "approvalId", id: approval.id)

        let request = UNNotificationRequest(
            identifier: "approval-\(approval.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func scheduleQuestionNotification(_ question: RemoteQuestion) {
        let content = UNMutableNotificationContent()
        content.title = "Agent 需要你的确认"
        content.body = question.question
        content.sound = .default
        content.userInfo = notificationUserInfo(idKey: "questionId", id: question.id)

        let request = UNNotificationRequest(
            identifier: "question-\(question.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func scheduleTaskStoppedNotification(_ payload: TaskStoppedPayload) {
        let content = UNMutableNotificationContent()
        content.title = payload.error == nil ? "任务已结束" : "任务异常中断"
        content.subtitle = payload.title ?? payload.conversationId
        content.body = payload.error ?? payload.summary ?? payload.terminationReason ?? "请查看会话详情"
        content.sound = .default
        content.userInfo = notificationUserInfo(
            idKey: "conversationId",
            id: payload.conversationId.isEmpty ? nil : payload.conversationId
        )

        let request = UNNotificationRequest(
            identifier: "stop-\(payload.conversationId)-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
    }

    func notificationUserInfo(idKey: String, id: String?) -> [String: String] {
        var info: [String: String] = [:]
        info[idKey] = id
        info["hostId"] = store.activeProfile?.id
        return info
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        await handleResponse(
            actionIdentifier: response.actionIdentifier,
            approvalId: userInfo["approvalId"] as? String,
            questionId: userInfo["questionId"] as? String,
            conversationId: userInfo["conversationId"] as? String,
            hostId: userInfo["hostId"] as? String
        )
    }

    func handleResponse(
        actionIdentifier: String,
        approvalId: String?,
        questionId: String?,
        conversationId: String?,
        hostId: String?
    ) async {
        if let approvalId {
            let decision: ApprovalDecision?
            switch actionIdentifier {
            case Self.approveActionId:
                decision = .allow
            case Self.denyActionId:
                decision = .deny
            case Self.deferActionId:
                decision = .ask
            default:
                decision = nil
            }

            if let decision {
                guard hostId == nil || hostId == store.activeProfile?.id else {
                    onOpenApprovalsTab?(hostId)
                    return
                }
                _ = await store.decide(
                    approvalId: approvalId,
                    decision: decision,
                    reason: "Decided from notification action"
                )
                return
            }
            if actionIdentifier == UNNotificationDefaultActionIdentifier {
                onOpenApprovalsTab?(hostId)
            }
            return
        }

        guard actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        if questionId != nil {
            onOpenApprovalsTab?(hostId)
        } else if let conversationId, !conversationId.isEmpty {
            onOpenConversation?(conversationId, hostId)
        }
    }
}
