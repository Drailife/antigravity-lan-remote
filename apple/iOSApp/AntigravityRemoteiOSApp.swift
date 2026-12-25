import SwiftUI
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
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.userBubbleStyle) private var userBubbleRaw = ChatBubbleStyle.classic.rawValue
    @AppStorage(ThemeStorageKeys.assistantBubbleStyle) private var assistantBubbleRaw = ChatBubbleStyle.classic.rawValue
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    private var uiTheme: AppUITheme {
        AppUITheme(rawValue: uiThemeRaw) ?? .modularCards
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
        ThemePalette.resolve(theme: uiTheme, colorScheme: effectiveColorScheme)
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
        .environment(\.appAppearanceMode, appearanceMode)
        .environment(\.userBubbleStyle, userBubbleStyle)
        .environment(\.assistantBubbleStyle, assistantBubbleStyle)
        .preferredColorScheme(appearanceMode.colorScheme)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                store.handleAppDidBecomeActive()
            }
        }
    }
}
