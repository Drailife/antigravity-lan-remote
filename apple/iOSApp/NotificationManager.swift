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
    var onOpenApprovalsTab: (@MainActor () -> Void)?
    var onOpenConversation: (@MainActor (String) -> Void)?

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
        content.userInfo = ["approvalId": approval.id]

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
        content.userInfo = ["questionId": question.id]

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
        if !payload.conversationId.isEmpty {
            content.userInfo = ["conversationId": payload.conversationId]
        }

        let request = UNNotificationRequest(
            identifier: "stop-\(payload.conversationId)-\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request)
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
        if let approvalId = userInfo["approvalId"] as? String {
            let decision: ApprovalDecision?
            switch response.actionIdentifier {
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
                _ = await self.store.decide(
                    approvalId: approvalId,
                    decision: decision,
                    reason: "Decided from notification action"
                )
                return
            }
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await MainActor.run {
                    self.onOpenApprovalsTab?()
                }
            }
            return
        }

        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            if userInfo["questionId"] as? String != nil {
                await MainActor.run {
                    self.onOpenApprovalsTab?()
                }
            } else if let conversationId = userInfo["conversationId"] as? String, !conversationId.isEmpty {
                await MainActor.run {
                    self.onOpenConversation?(conversationId)
                }
            }
        }
    }
}
