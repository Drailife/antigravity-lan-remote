import SwiftUI
import UIKit
import AntigravityRemoteShared

@main
struct AntigravityRemoteiOSApp: App {
    @State private var store: ApprovalStore
    @State private var draftStore = ChatDraftStore()
    @State private var discovery = BonjourDiscovery()
    @State private var notificationManager: NotificationManager
    @State private var watchBridge: PhoneWatchBridge

    init() {
        let store = ApprovalStore(
            credentialStore: KeychainCredentialStore(),
            snapshotStore: AppGroupSnapshotStore(),
            platform: "ios"
        )
        store.setHistoryMonths(UserDefaults.standard.object(forKey: "conversationHistoryMonths") as? Int ?? 1)
        let notifications = NotificationManager(store: store)
        let watchBridge = PhoneWatchBridge(store: store)

        store.onApprovalRequested = { [weak store] approval in
            guard store?.mode == .remote else { return }
            notifications.scheduleApprovalNotification(approval)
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
        _notificationManager = State(initialValue: notifications)
        _watchBridge = State(initialValue: watchBridge)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(
                store: store,
                draftStore: draftStore,
                discovery: discovery,
                watchBridge: watchBridge
            )
            .task {
                notificationManager.configure()
                watchBridge.activate()
                store.loadSavedProfiles()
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
    @State private var selectedTab = 0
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
            ConversationsView(store: store, draftStore: draftStore, selectedTab: $selectedTab)
                .opacity(selectedTab == 0 ? 1 : 0)
                .allowsHitTesting(selectedTab == 0)
                .zIndex(selectedTab == 0 ? 1 : 0)
                .accessibilityHidden(selectedTab != 0)

            ApprovalsView(store: store, selectedTab: $selectedTab)
                .opacity(selectedTab == 1 ? 1 : 0)
                .allowsHitTesting(selectedTab == 1)
                .zIndex(selectedTab == 1 ? 1 : 0)
                .accessibilityHidden(selectedTab != 1)

            SettingsView(store: store, discovery: discovery, watchBridge: watchBridge, selectedTab: $selectedTab)
                .opacity(selectedTab == 2 ? 1 : 0)
                .allowsHitTesting(selectedTab == 2)
                .zIndex(selectedTab == 2 ? 1 : 0)
                .accessibilityHidden(selectedTab != 2)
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
            if newPhase == .active {
                store.handleAppDidBecomeActive()
            }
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
