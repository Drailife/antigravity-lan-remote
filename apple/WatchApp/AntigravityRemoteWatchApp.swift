import SwiftUI
import WatchKit
import WidgetKit
import AntigravityRemoteShared

@main
struct AntigravityRemoteWatchApp: App {
    @State private var store: ApprovalStore
    @State private var connectivity: WatchConnectivityClient

    init() {
        let store = ApprovalStore(
            credentialStore: KeychainCredentialStore(),
            snapshotStore: AppGroupSnapshotStore(),
            platform: "watchos"
        )
        let connectivity = WatchConnectivityClient(store: store)

        store.onApprovalRequested = { [weak store] _ in
            if store?.mode == .remote {
                WKInterfaceDevice.current().play(.notification)
            }
            WidgetCenter.shared.reloadAllTimelines()
        }
        store.onQuestionRequested = { [weak store] _ in
            if store?.mode == .remote {
                WKInterfaceDevice.current().play(.notification)
            }
        }
        store.onTaskStopped = { [weak store] _ in
            if store?.mode == .remote {
                WKInterfaceDevice.current().play(.success)
            }
            WidgetCenter.shared.reloadAllTimelines()
        }

        _store = State(initialValue: store)
        _connectivity = State(initialValue: connectivity)
    }

    var body: some Scene {
        WindowGroup {
            WatchRootView(store: store, connectivity: connectivity)
                .task {
                    connectivity.activate()
                    store.loadSavedProfiles()
                }
                .onChange(of: store.pendingApprovals.count) { _, _ in
                    WidgetCenter.shared.reloadAllTimelines()
                }
        }
    }
}

struct WatchRootView: View {
    @Bindable var store: ApprovalStore
    var connectivity: WatchConnectivityClient
    @State private var selectedPage = 0

    var body: some View {
        TabView(selection: $selectedPage) {
            WatchApprovalsView(store: store, connectivity: connectivity)
                .tag(0)

            WatchConversationsView(store: store, connectivity: connectivity)
                .tag(1)
        }
        .tabViewStyle(.verticalPage)
        .onChange(of: store.pendingApprovals.count) { oldCount, newCount in
            if newCount > oldCount {
                selectedPage = 0
            }
        }
    }
}
