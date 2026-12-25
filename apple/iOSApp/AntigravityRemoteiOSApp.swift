import SwiftUI
import UIKit
import AntigravityRemoteShared

extension Notification.Name {
    static let dismissAppModals = Self("agy.dismissModals")
}

struct ConversationNavigationRequest: Equatable {
    let conversationId: String
    let hostId: String?
    private let nonce = UUID()

    enum Resolution: Equatable {
        case waiting, open(ConversationSummary), missing, hostChanged
    }

    func resolve(
        activeHostId: String?,
        connectionState: ConnectionState,
        conversations: [ConversationSummary],
        didRefresh: Bool
    ) -> Resolution {
        guard hostId == activeHostId else { return .hostChanged }
        if let match = conversations.first(where: { $0.id == conversationId }) {
            return .open(match)
        }
        if didRefresh { return .missing }
        if case .connected = connectionState, !conversations.isEmpty { return .missing }
        return .waiting
    }
}

@Observable
@MainActor
final class AppNavigationRouter {
    var selectedTab: Int = 0
    var requestedConversation: ConversationNavigationRequest?
    var notice: String?
    private let store: ApprovalStore

    init(store: ApprovalStore) {
        self.store = store
    }

    func openApprovals(hostId: String? = nil) {
        guard prepareNavigation(hostId: hostId) else { return }
        selectedTab = 1
    }

    func openConversation(id: String, hostId: String? = nil) {
        guard !id.isEmpty, prepareNavigation(hostId: hostId) else { return }
        requestedConversation = ConversationNavigationRequest(conversationId: id, hostId: store.activeProfile?.id)
        selectedTab = 0
    }

    private func prepareNavigation(hostId: String?) -> Bool {
        requestedConversation = nil
        notice = nil
        NotificationCenter.default.post(name: .dismissAppModals, object: nil)
        if let hostId, hostId != store.activeProfile?.id {
            guard let profile = store.savedProfiles.first(where: { $0.id == hostId }) else {
                notice = "此通知来自未配对或已移除的电脑，无法打开。"
                return false
            }
            store.connect(profile: profile)
        }
        return true
    }
}

@main
struct AntigravityRemoteiOSApp: App {
    @State private var store: ApprovalStore
    @State private var draftStore = ChatDraftStore()
    @State private var discovery = BonjourDiscovery()
    @State private var router: AppNavigationRouter
    @State private var notificationManager: NotificationManager
    @State private var watchBridge: PhoneWatchBridge

    init() {
        let store = ApprovalStore(
            credentialStore: KeychainCredentialStore(),
            snapshotStore: AppGroupSnapshotStore(),
            platform: "ios"
        )
        store.setHistoryMonths(UserDefaults.standard.object(forKey: "conversationHistoryMonths") as? Int ?? 1)
        let router = AppNavigationRouter(store: store)
        let notifications = NotificationManager(store: store)
        let watchBridge = PhoneWatchBridge(store: store)

        notifications.onOpenApprovalsTab = { hostId in
            router.openApprovals(hostId: hostId)
        }
        notifications.onOpenConversation = { conversationId, hostId in
            router.openConversation(id: conversationId, hostId: hostId)
        }

        store.onApprovalRequested = { [weak store] approval in
            guard store?.mode == .remote else { return }
            notifications.scheduleApprovalNotification(approval)
        }
        store.onApprovalResolved = { approvalId in
            notifications.clearApprovalNotification(approvalId: approvalId)
        }
        store.onTaskStopped = { [weak store] stopped in
            guard store?.mode == .remote else { return }
            notifications.scheduleTaskStoppedNotification(stopped)
        }
        store.onQuestionRequested = { [weak store] question in
            guard store?.mode == .remote else { return }
            notifications.scheduleQuestionNotification(question)
        }

        _store = State(initialValue: store)
        _router = State(initialValue: router)
        _notificationManager = State(initialValue: notifications)
        _watchBridge = State(initialValue: watchBridge)
        store.loadSavedProfiles()
        notifications.configure()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                store: store,
                draftStore: draftStore,
                discovery: discovery,
                watchBridge: watchBridge,
                router: router
            )
            .task {
                watchBridge.activate()
                if let active = store.activeProfile {
                    watchBridge.syncProfile(active)
                }
            }
            .onChange(of: store.activeProfile) { _, newProfile in
                if let newProfile {
                    watchBridge.syncProfile(newProfile)
                } else {
                    watchBridge.clearProfile()
                }
            }
        }
    }
}

struct RootTabView: View {
    @Bindable var store: ApprovalStore
    @Bindable var draftStore: ChatDraftStore
    @Bindable var discovery: BonjourDiscovery
    var watchBridge: PhoneWatchBridge
    @Bindable var router: AppNavigationRouter
    @AppStorage(ThemeStorageKeys.uiTheme) private var uiThemeRaw = AppUITheme.modularCards.rawValue
    @AppStorage(ThemeStorageKeys.visualTheme) private var visualThemeRaw = AppVisualTheme.classic.rawValue
    @AppStorage(ThemeStorageKeys.ambientEffectsEnabled) private var ambientEffectsEnabled = true
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.userBubbleStyle) private var userBubbleRaw = ChatBubbleStyle.classic.rawValue
    @AppStorage(ThemeStorageKeys.assistantBubbleStyle) private var assistantBubbleRaw = ChatBubbleStyle.classic.rawValue
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var uiTheme: AppUITheme {
        AppUITheme(rawValue: uiThemeRaw) ?? .modularCards
    }

    private var visualTheme: AppVisualTheme {
        AppVisualTheme(rawValue: visualThemeRaw) ?? .classic
    }

    private var appearanceMode: AppAppearanceMode {
        AppAppearanceMode(rawValue: appearanceModeRaw) ?? .system
    }

    private var userBubbleStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: userBubbleRaw) ?? .classic
    }

    private var assistantBubbleStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: assistantBubbleRaw) ?? .classic
    }

    private var effectiveColorScheme: ColorScheme {
        appearanceMode.colorScheme ?? systemColorScheme
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: effectiveColorScheme)
    }

    var body: some View {
        ZStack {
            ConversationsView(
                store: store,
                draftStore: draftStore,
                selectedTab: $router.selectedTab,
                requestedConversation: $router.requestedConversation,
                notice: $router.notice
            )
                .opacity(router.selectedTab == 0 ? 1 : 0)
                .allowsHitTesting(router.selectedTab == 0)
                .zIndex(router.selectedTab == 0 ? 1 : 0)
                .accessibilityHidden(router.selectedTab != 0)

            ApprovalsView(
                store: store,
                selectedTab: $router.selectedTab,
                onOpenConversation: { conversationId in
                    router.openConversation(id: conversationId)
                }
            )
                .opacity(router.selectedTab == 1 ? 1 : 0)
                .allowsHitTesting(router.selectedTab == 1)
                .zIndex(router.selectedTab == 1 ? 1 : 0)
                .accessibilityHidden(router.selectedTab != 1)

            SettingsView(store: store, discovery: discovery, watchBridge: watchBridge, selectedTab: $router.selectedTab)
                .opacity(router.selectedTab == 2 ? 1 : 0)
                .allowsHitTesting(router.selectedTab == 2)
                .zIndex(router.selectedTab == 2 ? 1 : 0)
                .accessibilityHidden(router.selectedTab != 2)
        }
        .tint(palette.accent)
        .environment(\.appUITheme, uiTheme)
        .environment(\.appVisualTheme, visualTheme)
        .environment(\.ambientEffectsEnabled, ambientEffectsEnabled)
        .environment(\.appAppearanceMode, appearanceMode)
        .environment(\.userBubbleStyle, userBubbleStyle)
        .environment(\.assistantBubbleStyle, assistantBubbleStyle)
        .preferredColorScheme(appearanceMode.colorScheme)
        .scrollDismissesKeyboard(.interactively)
        .background(GlobalKeyboardDismissInstaller())
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                store.handleAppDidBecomeActive()
            case .inactive, .background:
                draftStore.flushPendingWrites()
            @unknown default:
                break
            }
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { router.notice != nil },
                set: { if !$0 { router.notice = nil } }
            ),
            presenting: router.notice
        ) { _ in
            Button("好", role: .cancel) {}
        } message: { notice in
            Text(notice)
        }
    }
}

/// 在应用主窗口挂载全局轻点手势：键盘弹出时点击非输入区域自动收起键盘，
/// 同时不拦截按钮、选择器、列表滚动或文本输入框内部的光标/选区操作。
private struct GlobalKeyboardDismissInstaller: UIViewRepresentable {
    func makeUIView(context: Context) -> KeyboardDismissHostView {
        KeyboardDismissHostView()
    }

    func updateUIView(_ uiView: KeyboardDismissHostView, context: Context) {
        uiView.attachIfNeeded()
    }
}

private final class KeyboardDismissHostView: UIView {
    override func didMoveToWindow() {
        super.didMoveToWindow()
        attachIfNeeded()
    }

    func attachIfNeeded() {
        guard let window else { return }
        KeyboardDismissController.shared.attach(to: window)
    }
}

@MainActor
private final class KeyboardDismissController: NSObject, UIGestureRecognizerDelegate {
    static let shared = KeyboardDismissController()
    private var isKeyboardVisible = false
    private let attachedWindows = NSHashTable<UIWindow>.weakObjects()

    override private init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillShow),
            name: UIResponder.keyboardWillShowNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
    }

    @objc private func handleKeyboardWillShow() {
        isKeyboardVisible = true
    }

    @objc private func handleKeyboardWillHide() {
        isKeyboardVisible = false
    }

    func attach(to window: UIWindow) {
        guard !attachedWindows.contains(window) else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleWindowTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        attachedWindows.add(window)
    }

    @objc private func handleWindowTap(_ recognizer: UITapGestureRecognizer) {
        guard isKeyboardVisible, let window = recognizer.view as? UIWindow else { return }
        window.endEditing(true)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard isKeyboardVisible else { return false }
        var current = touch.view
        while let view = current {
            if view is UITextField || view is UITextView || view is UISearchBar || view is UITextInput {
                return false
            }
            let typeName = String(describing: type(of: view))
            if typeName.contains("TextSelection")
                || typeName.contains("EditMenu")
                || typeName.contains("CalloutBar")
                || typeName.contains("Keyboard") {
                return false
            }
            current = view.superview
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
