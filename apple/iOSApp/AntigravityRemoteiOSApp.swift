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

    var body: some View {
        TabView(selection: $selectedTab) {
            ConversationsView(store: store, draftStore: draftStore, selectedTab: $selectedTab)
                .tabItem {
                    Label("会话", systemImage: "bubble.left.and.bubble.right")
                }
                .tag(0)

            ApprovalsView(store: store)
                .tabItem {
                    Label("待处理", systemImage: "checkmark.shield")
                }
                .badge(store.pendingApprovals.count + store.pendingQuestions.count)
                .tag(1)

            SettingsView(store: store, discovery: discovery, watchBridge: watchBridge)
                .tabItem {
                    Label("设置", systemImage: "gearshape")
                }
                .tag(2)
        }
    }
}
