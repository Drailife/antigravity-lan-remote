import SwiftUI
import AntigravityRemoteShared

struct SettingsView: View {
    @Bindable var store: ApprovalStore
    @Bindable var discovery: BonjourDiscovery
    var watchBridge: PhoneWatchBridge
    @Binding var selectedTab: Int

    @AppStorage(ThemeStorageKeys.uiTheme) private var uiThemeRaw = AppUITheme.modularCards.rawValue
    @AppStorage(ThemeStorageKeys.visualTheme) private var visualThemeRaw = AppVisualTheme.classic.rawValue
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.userBubbleStyle) private var userBubbleRaw = ChatBubbleStyle.classic.rawValue
    @AppStorage(ThemeStorageKeys.assistantBubbleStyle) private var assistantBubbleRaw = ChatBubbleStyle.classic.rawValue
    @Environment(\.colorScheme) private var colorScheme

    @State private var showPairingSheet = false
    @State private var isPairing = false
    @State private var showThemeGallery = false
    @State private var showBubbleGallery = false
    @State private var editingNetworkProfile: HostProfile?
    private let bgStore = ChatBackgroundStore.shared

    private var selectedTheme: AppUITheme {
        AppUITheme(rawValue: uiThemeRaw) ?? .modularCards
    }

    private var selectedVisualTheme: AppVisualTheme {
        AppVisualTheme(rawValue: visualThemeRaw) ?? .classic
    }

    private var selectedAppearance: AppAppearanceMode {
        AppAppearanceMode(rawValue: appearanceModeRaw) ?? .system
    }

    private var selectedUserBubble: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: userBubbleRaw) ?? .classic
    }

    private var selectedAssistantBubble: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: assistantBubbleRaw) ?? .classic
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: selectedTheme, visualTheme: selectedVisualTheme, colorScheme: colorScheme)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            ForEach(AppUITheme.allCases) { theme in
                                ThemePreviewOptionCard(
                                    theme: theme,
                                    isSelected: selectedTheme == theme,
                                    previewScheme: selectedAppearance.colorScheme ?? colorScheme,
                                    visualTheme: selectedVisualTheme
                                ) {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    withAnimation(.snappy(duration: 0.22)) {
                                        uiThemeRaw = theme.rawValue
                                    }
                                }
                            }
                        }

                        Text(selectedTheme.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)

                    Picker("显示外观", selection: Binding(
                        get: { selectedAppearance },
                        set: { newMode in
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            appearanceModeRaw = newMode.rawValue
                        }
                    )) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.icon).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.vertical, 2)

                    Button {
                        showThemeGallery = true
                    } label: {
                        HStack(spacing: 12) {
                            Text(selectedVisualTheme.emoji)
                                .font(.system(size: 16))
                                .frame(width: 32, height: 32)
                                .background(
                                    LinearGradient(
                                        colors: selectedVisualTheme.swatchColors,
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("全局主题与对话背景")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("\(selectedVisualTheme.title) · 背景：\(bgStore.config.mode.title)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showBubbleGallery = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "paintpalette.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(
                                    LinearGradient(
                                        colors: [Color(red: 0.96, green: 0.56, blue: 0.72), Color(red: 0.48, green: 0.64, blue: 0.98)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                            VStack(alignment: .leading, spacing: 2) {
                                Text("聊天气泡装扮")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("我：\(selectedUserBubble.title) · AI：\(selectedAssistantBubble.title)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("外观与主题")
                } footer: {
                    Text("8 套全局主题、对话背景（含透明 PNG 主体贴图）与 15 款聊天气泡均支持浅色和暗黑模式，切换后立即生效。")
                }

                Section("已绑定设备") {
                    if store.savedProfiles.isEmpty {
                        Text("尚未绑定任何电脑。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.savedProfiles) { profile in
                            HStack {
                                Button {
                                    store.connect(profile: profile)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(profile.displayName)
                                                .font(.subheadline.bold())
                                                .foregroundStyle(.primary)
                                            if store.activeProfile?.id == profile.id {
                                                Text("当前")
                                                    .font(.caption2.bold())
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(.green.opacity(0.2), in: Capsule())
                                                    .foregroundStyle(.green)
                                            }
                                        }
                                        if let custom = profile.customName, !custom.isEmpty, custom != profile.hostName {
                                            Text(profile.hostName)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                        HStack(spacing: 5) {
                                            Text("LAN: \(profile.useTLS ? "https" : "http")://\(profile.lanHost):\(profile.port)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                            if profile.useTLS && profile.tlsFingerprint != nil {
                                                Label("TLS 锁定", systemImage: "lock.shield.fill")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.green)
                                            } else if !profile.useTLS {
                                                Text("明文")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        if let remote = profile.remoteEndpoint, !remote.host.isEmpty {
                                            Text("VPS: https://\(remote.host):\(remote.port) · \(preferenceLabel(profile.effectiveConnectionPreference))")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.purple)
                                        } else if profile.effectiveConnectionPreference == .lanOnly {
                                            Text("连接策略：\(preferenceLabel(.lanOnly))")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let ts = profile.tailscaleHost, !ts.isEmpty {
                                            Text("Tailscale: \(ts):\(profile.port)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                }
                                Spacer()
                                Button {
                                    editingNetworkProfile = profile
                                } label: {
                                    Image(systemName: "network")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                store.removeProfile(id: store.savedProfiles[index].id)
                            }
                        }
                    }

                    Button {
                        showPairingSheet = true
                    } label: {
                        Label("添加 / 配对电脑", systemImage: "qrcode.viewfinder")
                    }
                }

                if !store.savedProfiles.isEmpty {
                    Section("Agent 管理") {
                        ForEach(store.savedProfiles) { profile in
                            NavigationLink {
                                AgentSettingsView(store: store, profileID: profile.id)
                            } label: {
                                LabeledContent(profile.displayName, value: (profile.agentPreferences ?? AgentPreferences()).defaultProvider.agentName)
                            }
                        }
                    }
                }

                Section {
                    Picker("拉取会话范围", selection: Binding(
                        get: { store.historyMonths },
                        set: { months in
                            UserDefaults.standard.set(months, forKey: "conversationHistoryMonths")
                            store.setHistoryMonths(months)
                        }
                    )) {
                        Text("最近一个月").tag(1)
                        Text("最近三个月").tag(3)
                        Text("最近半年").tag(6)
                        Text("最近一年").tag(12)
                        Text("全部").tag(0)
                    }
                } header: {
                    Text("会话同步")
                } footer: {
                    Text("按最后更新时间筛选，适用于所有电脑。进行中和待审批的会话始终显示。更改范围不会删除历史记录。")
                }

                Section("审批过滤与推送") {
                    NavigationLink {
                        RulesEditorView(store: store)
                    } label: {
                        Label("审批过滤规则", systemImage: "slider.horizontal.3")
                    }
                    .disabled(store.activeProfile == nil)

                    NavigationLink {
                        BarkSettingsView(store: store)
                    } label: {
                        HStack {
                            Label("Bark 离线推送", systemImage: "bell.badge")
                            Spacer()
                            Text(store.notificationSettings?.bark.enabled == true ? "已开启" : "未开启")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .disabled(store.activeProfile == nil)
                }

                if watchBridge.isPaired {
                    Section("Apple Watch 同步") {
                        HStack {
                            Text("配对状态")
                            Spacer()
                            Text(watchBridge.isWatchAppInstalled ? "已安装 Watch App" : "未安装 Watch App")
                                .foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("即时可达")
                            Spacer()
                            Text(watchBridge.isReachable ? "在线" : "后台/未直连")
                                .foregroundStyle(.secondary)
                        }
                        if let lastSync = watchBridge.lastSyncAt {
                            HStack {
                                Text("最近同步")
                                Spacer()
                                Text(lastSync, style: .relative)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button("重新同步凭证到手表") {
                            if let active = store.activeProfile {
                                watchBridge.syncProfile(active)
                            }
                        }
                        .disabled(store.activeProfile == nil || !watchBridge.isSupported)
                    }
                }

                Section("局域网与远程说明") {
                    Text("纯局域网无 APNs 模式下，iPhone 退入后台约 30 秒后系统可能挂起 WebSocket。外出脱离 Wi-Fi 时可点击设备右侧网络图标配置公网 VPS（HTTPS/WSS）或 Tailscale 私网备用地址；连接策略支持「自动」「局域网」「VPS」，公共 Wi-Fi 下建议选择「VPS」防止明文探测局域网。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, 76, for: .scrollContent)
            .background(ThemeCanvasBackdrop(palette: palette))
            .overlay(alignment: .bottom) {
                SlimFloatingTabBar(
                    selectedTab: $selectedTab,
                    pendingCount: store.pendingApprovals.count + store.pendingQuestions.count,
                    palette: palette
                )
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showPairingSheet) {
                PairingSheetView(store: store, discovery: discovery, isPairing: $isPairing)
            }
            .sheet(isPresented: $showThemeGallery) {
                ThemeGallerySheet(bgStore: bgStore)
            }
            .sheet(isPresented: $showBubbleGallery) {
                ChatBubbleGallerySheet()
            }
            .sheet(item: $editingNetworkProfile) { profile in
                HostNetworkSettingsSheet(profile: profile) { updated in
                    store.updateProfile(updated)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("agy.dismissModals"))) { _ in
                showThemeGallery = false
                showBubbleGallery = false
                editingNetworkProfile = nil
                if !isPairing {
                    showPairingSheet = false
                }
            }
        }
    }

    private func preferenceLabel(_ pref: ConnectionPreference) -> String {
        switch pref {
        case .auto: "自动"
        case .lanOnly: "局域网"
        case .remoteFirst, .remoteOnly: "VPS"
        }
    }
}

struct HostNetworkSettingsSheet: View {
    let profile: HostProfile
    let onSave: (HostProfile) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var customName: String
    @State private var remoteHost: String
    @State private var remotePortText: String
    @State private var preference: ConnectionPreference
    @State private var tailscaleHost: String
    @State private var isTesting = false
    @State private var testGeneration = 0
    @State private var testStatusMessage: String?
    @State private var testSucceeded = false
    @State private var errorMessage: String?

    init(profile: HostProfile, onSave: @escaping (HostProfile) -> Void) {
        self.profile = profile
        self.onSave = onSave
        _customName = State(initialValue: profile.customName ?? "")
        _remoteHost = State(initialValue: profile.remoteEndpoint?.host ?? "")
        _remotePortText = State(initialValue: String(profile.remoteEndpoint?.port ?? 443))
        let initialPref = profile.effectiveConnectionPreference
        _preference = State(initialValue: initialPref == .remoteFirst ? .remoteOnly : initialPref)
        _tailscaleHost = State(initialValue: profile.tailscaleHost ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("例如：家里 Mac / 联想 Win", text: $customName)
                        if !customName.isEmpty {
                            Button {
                                customName = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: {
                    Text("自定义设备名称")
                } footer: {
                    Text("留空则默认显示系统主机名（\(profile.hostName)）。仅保存在本机，随时可改。")
                }

                Section {
                    TextField("公网 IP 或域名（例如 203.0.113.10）", text: $remoteHost)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("HTTPS 端口（默认 443）", text: $remotePortText)
                        .keyboardType(.numberPad)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("连接策略")
                            Spacer()
                            Picker("连接策略", selection: $preference) {
                                Text("自动").tag(ConnectionPreference.auto)
                                Text("局域网").tag(ConnectionPreference.lanOnly)
                                Text("VPS").tag(ConnectionPreference.remoteOnly)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 210)
                        }
                        Text(preferenceHint)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    Button {
                        testRemoteConnection()
                    } label: {
                        HStack {
                            Label(isTesting ? "正在测试远程连接…" : "测试远程 HTTPS 连接", systemImage: "checkmark.shield")
                            if isTesting {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || remoteHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let testStatusMessage {
                        Text(testStatusMessage)
                            .font(.caption)
                            .foregroundStyle(testSucceeded ? .green : .red)
                    }
                } header: {
                    Text("远程公网服务器（HTTPS / WSS）")
                } footer: {
                    Text("远程通道强制使用 HTTPS/WSS，并在 电脑端运行于隔离远程端口，仅允许已配对设备凭证访问。留空公网地址可关闭远程通道。")
                }

                Section {
                    HStack {
                        Label(
                            profile.useTLS ? "已启用 HTTPS（证书指纹已锁定）" : "未启用（明文 HTTP）",
                            systemImage: profile.useTLS ? "lock.shield.fill" : "exclamationmark.shield"
                        )
                        .font(.subheadline)
                        .foregroundStyle(profile.useTLS ? .green : .orange)
                    }
                    if let pin = profile.tlsFingerprint, pin.count >= 16 {
                        Text("SHA-256: \(pin.prefix(12))…\(pin.suffix(8))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("局域网传输安全（LAN TLS）")
                } footer: {
                    Text(profile.useTLS
                         ? "局域网通信已强制使用 HTTPS/WSS 并校验 电脑专属证书指纹，公共 Wi-Fi 无法劫持或窃取凭证。"
                         : "连接远程 HTTPS 后会自动同步 电脑的局域网证书指纹并升级加密。")
                }

                Section {
                    TextField("例如 100.64.x.y", text: $tailscaleHost)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    Text("Tailscale / 私网备用地址（可选）")
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("网络与远程设置")
            .onChange(of: remoteHost) { _, _ in invalidateTestState() }
            .onChange(of: remotePortText) { _, _ in invalidateTestState() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                }
            }
        }
    }

    private var preferenceHint: String {
        switch preference {
        case .auto:
            "优先直连局域网，不可达时自动切换 VPS"
        case .lanOnly:
            "仅直连局域网 / Tailscale，不经过 VPS"
        case .remoteFirst, .remoteOnly:
            "仅通过公网 VPS 连接（外出或公共 Wi-Fi 最安全）"
        }
    }

    private func invalidateTestState() {
        testGeneration += 1
        testStatusMessage = nil
        testSucceeded = false
        errorMessage = nil
    }

    private func parseRemoteEndpoint() -> Result<RemoteEndpoint?, ValidationError> {
        let raw = remoteHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return .success(nil) }

        let parsedHost: String
        var parsedPort: Int? = nil

        if raw.contains("://") || raw.contains("/") {
            let candidate = raw.contains("://") ? raw : "https://\(raw)"
            guard let components = URLComponents(string: candidate),
                  let host = components.host, !host.isEmpty else {
                return .failure(.message("远程地址格式无效，请输入公网 IP 或域名（例如 203.0.113.10）。"))
            }
            parsedHost = host
            parsedPort = components.port
        } else if let colon = raw.lastIndex(of: ":"), !raw.contains("["), raw.firstIndex(of: ":") == colon {
            let hostPart = String(raw[..<colon])
            let portPart = String(raw[raw.index(after: colon)...])
            guard !hostPart.isEmpty, let port = Int(portPart), (1...65535).contains(port) else {
                return .failure(.message("远程地址或端口格式无效。"))
            }
            parsedHost = hostPart
            parsedPort = port
        } else {
            parsedHost = raw
        }

        let cleanHost = parsedHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedHost = !cleanHost.isEmpty && cleanHost.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 || $0 == 58
        }
        guard allowedHost else {
            return .failure(.message("远程主机包含无效字符，请输入纯 IP 或域名。"))
        }

        let port: Int
        if let embedded = parsedPort {
            guard (1...65535).contains(embedded) else {
                return .failure(.message("HTTPS 端口号无效（应为 1–65535）。"))
            }
            port = embedded
        } else {
            guard let manual = Int(remotePortText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...65535).contains(manual) else {
                return .failure(.message("HTTPS 端口号无效（应为 1–65535）。"))
            }
            port = manual
        }

        let preservedPin: String? =
            (profile.remoteEndpoint?.host == cleanHost && profile.remoteEndpoint?.port == port)
            ? profile.remoteEndpoint?.tlsFingerprint
            : nil
        return .success(RemoteEndpoint(host: cleanHost, port: port, tlsFingerprint: preservedPin))
    }

    private enum ValidationError: Error {
        case message(String)
        var text: String {
            switch self {
            case let .message(value): value
            }
        }
    }

    private func testRemoteConnection() {
        errorMessage = nil
        let endpoint: RemoteEndpoint
        switch parseRemoteEndpoint() {
        case let .success(value?):
            endpoint = value
        case .success(nil):
            testSucceeded = false
            testStatusMessage = "请先填写公网 IP 或域名。"
            return
        case let .failure(err):
            testSucceeded = false
            testStatusMessage = err.text
            return
        }
        testGeneration += 1
        let currentGen = testGeneration
        isTesting = true
        testStatusMessage = nil
        Task {
            do {
                let status = try await LanBridgeClient.testRemoteStatus(
                    endpoint: endpoint,
                    deviceToken: profile.deviceToken,
                    platform: "ios"
                )
                guard currentGen == testGeneration else { return }
                testSucceeded = true
                testStatusMessage = "连接成功：\(status.hostName)（\(status.mode == .remote ? "离开模式" : "在桌模式")）"
            } catch {
                guard currentGen == testGeneration else { return }
                testSucceeded = false
                testStatusMessage = "连接失败：\(error.localizedDescription)"
            }
            if currentGen == testGeneration {
                isTesting = false
            }
        }
    }

    private func save() {
        errorMessage = nil
        var updated = profile
        switch parseRemoteEndpoint() {
        case let .success(endpoint?):
            updated.remoteEndpoint = endpoint
            updated.connectionPreference = preference
        case .success(nil):
            if preference == .remoteOnly || preference == .remoteFirst {
                errorMessage = "选择「VPS」连接策略时，请先填写公网 IP 或域名。"
                return
            }
            updated.remoteEndpoint = nil
            updated.connectionPreference = preference
        case let .failure(err):
            errorMessage = err.text
            return
        }
        let ts = tailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.tailscaleHost = ts.isEmpty ? nil : ts
        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.customName = trimmedName.isEmpty ? nil : trimmedName
        onSave(updated)
        dismiss()
    }
}

struct PairingSheetView: View {
    @Bindable var store: ApprovalStore
    @Bindable var discovery: BonjourDiscovery
    @Binding var isPairing: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var host = ""
    @State private var portText = "18765"
    @State private var pairCode = ""
    @State private var deviceName = "My iPhone"
    @State private var useTLS = false
    @State private var tlsFingerprint: String?
    @State private var showQRScanner = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("扫码配对（推荐）") {
                    Button {
                        showQRScanner = true
                    } label: {
                        Label("扫描 电脑端二维码", systemImage: "qrcode.viewfinder")
                    }
                }
                .disabled(isPairing)

                Section("局域网自动发现 (_agyremote._tcp)") {
                    if discovery.discoveredBridges.isEmpty {
                        HStack {
                            ProgressView()
                            Text("正在扫描局域网中的电脑…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        ForEach(discovery.discoveredBridges) { bridge in
                            Button {
                                host = bridge.host
                                portText = String(bridge.port)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(bridge.name)
                                    Text("\(bridge.host):\(bridge.port)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .disabled(isPairing)

                Section("手动输入 / 核对参数") {
                    TextField("电脑 IP 或 Tailscale IP", text: $host)
                        .autocorrectionDisabled()
                    TextField("端口（默认 18765）", text: $portText)
                        .keyboardType(.numberPad)
                    TextField("6 位动态配对码", text: $pairCode)
                        .keyboardType(.numberPad)
                    TextField("设备名称", text: $deviceName)
                    Toggle("启用 LAN TLS（自签证书）", isOn: $useTLS)
                }
                .disabled(isPairing)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("配对电脑")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isPairing ? "配对中…" : "配对") {
                        performPairing()
                    }
                    .disabled(isPairing || host.isEmpty || pairCode.count != 6)
                }
            }
            .onAppear { discovery.start() }
            .onDisappear { discovery.stop() }
            .sheet(isPresented: $showQRScanner) {
                QRScannerView { scanned in
                    showQRScanner = false
                    guard !isPairing else { return }
                    if let uri = PairingURI.parse(scanned) {
                        host = uri.host
                        portText = String(uri.port)
                        pairCode = uri.code
                        if let tls = uri.tlsFingerprint, !tls.isEmpty {
                            useTLS = true
                            tlsFingerprint = tls
                        }
                    } else {
                        errorMessage = "无法识别配对二维码，请扫描 电脑端 LAN Remote 二维码。"
                    }
                }
            }
        }
    }

    private func performPairing() {
        guard !isPairing else { return }
        guard let port = Int(portText), (1...65535).contains(port) else {
            errorMessage = "端口号无效"
            return
        }
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let selectedUseTLS = useTLS
        let selectedFingerprint = tlsFingerprint
        let trimmedCode = pairCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDeviceName = deviceName.isEmpty ? "iPhone" : deviceName

        isPairing = true
        errorMessage = nil
        Task {
            defer { isPairing = false }
            do {
                let response = try await LanBridgeClient.pair(
                    host: trimmedHost,
                    port: port,
                    useTLS: selectedUseTLS,
                    tlsFingerprint: selectedFingerprint,
                    pairCode: trimmedCode,
                    deviceName: resolvedDeviceName,
                    deviceType: "ios",
                    devicePublicId: UUID().uuidString
                )
                let profile = HostProfile(
                    id: response.bridgeId,
                    hostName: response.hostName,
                    lanHost: trimmedHost,
                    tailscaleHost: nil,
                    port: port,
                    deviceId: response.deviceId,
                    deviceToken: response.deviceToken,
                    useTLS: selectedUseTLS,
                    tlsFingerprint: selectedFingerprint,
                    lastConnectedAt: Date()
                )
                store.addAndConnect(profile: profile)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct RulesEditorView: View {
    @Bindable var store: ApprovalStore
    @State private var respectHostTurboMode = true
    @State private var autoAllowReadOnly = true
    @State private var autoApproveSafe = false
    @State private var allowText = ""
    @State private var denyText = ""
    @State private var highRiskText = ""
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("基础策略") {
                Toggle("自动审批非高危操作（仅拦截高危命令与跨目录写入）", isOn: $autoApproveSafe)
                Toggle("跟随 Antigravity Turbo 模式（不弹窗）", isOn: $respectHostTurboMode)
                Toggle("自动放行只读工具", isOn: $autoAllowReadOnly)
            }
            Section("白名单命令正则（每行一条）") {
                TextEditor(text: $allowText)
                    .font(.caption.monospaced())
                    .frame(minHeight: 100)
            }
            Section("硬拒绝命令正则（每行一条）") {
                TextEditor(text: $denyText)
                    .font(.caption.monospaced())
                    .frame(minHeight: 80)
            }
            Section("高危标记正则（每行一条）") {
                TextEditor(text: $highRiskText)
                    .font(.caption.monospaced())
                    .frame(minHeight: 80)
            }
            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("审批过滤规则")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let current = store.rules
                    let updated = ApprovalRules(
                        autoAllowReadOnly: autoAllowReadOnly,
                        respectHostTurboMode: respectHostTurboMode,
                        autoApproveSafe: autoApproveSafe,
                        readOnlyTools: current?.readOnlyTools ?? [],
                        allowCommandPatterns: splitLines(allowText),
                        denyCommandPatterns: splitLines(denyText),
                        highRiskPatterns: splitLines(highRiskText),
                        projectOverrides: current?.projectOverrides ?? [:]
                    )
                    Task {
                        let ok = await store.saveRules(updated)
                        statusMessage = ok ? "规则已同步到电脑。" : (store.lastError ?? "保存失败")
                    }
                }
            }
        }
        .onAppear {
            if let rules = store.rules {
                respectHostTurboMode = rules.respectHostTurboMode
                autoAllowReadOnly = rules.autoAllowReadOnly
                autoApproveSafe = rules.autoApproveSafe
                allowText = rules.allowCommandPatterns.joined(separator: "\n")
                denyText = rules.denyCommandPatterns.joined(separator: "\n")
                highRiskText = rules.highRiskPatterns.joined(separator: "\n")
            }
        }
    }

    private func splitLines(_ raw: String) -> [String] {
        raw.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

struct BarkSettingsView: View {
    @Bindable var store: ApprovalStore
    @State private var enabled = false
    @State private var barkUrlOrKey = ""
    @State private var serverUrl = "https://api.day.app"
    @State private var deviceKey = ""
    @State private var group = "Antigravity"
    @State private var sound = ""
    @State private var notifyOnApproval = true
    @State private var notifyOnTaskStopped = true
    @State private var notifyOnQuestion = true
    @State private var notifyOnError = true
    @State private var isTesting = false
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("Bark 推送开关") {
                Toggle("启用 Bark 离线推送（锁屏必达）", isOn: $enabled)
            }

            Section {
                TextField("粘贴完整 Bark 链接（如 https://api.day.app/你的Key）", text: $barkUrlOrKey)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: barkUrlOrKey) { _, newValue in
                        applyQuickUrl(newValue)
                    }
                TextField("服务器地址", text: $serverUrl)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("Device Key", text: $deviceKey)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                TextField("通知分组（默认 Antigravity）", text: $group)
                TextField("铃声名称（可选，如 minuet）", text: $sound)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                Text("Bark 凭据")
            } footer: {
                Text("在 iPhone 上安装 Bark App 后复制推送链接粘贴到上方第一栏即可自动拆分服务器与 Key。支持自建 Bark 服务器。")
            }

            Section("推送事件") {
                Toggle("任务完成 / AI 回复结束", isOn: $notifyOnTaskStopped)
                Toggle("工具待审批提醒", isOn: $notifyOnApproval)
                Toggle("MCP 远程提问", isOn: $notifyOnQuestion)
                Toggle("任务异常报错", isOn: $notifyOnError)
            }

            Section {
                Button {
                    Task {
                        isTesting = true
                        statusMessage = nil
                        let saved = await saveCurrentSettings()
                        if saved {
                            let result = await store.sendTestNotification()
                            statusMessage = result.ok ? "测试推送已发送，请查看 Bark 通知。" : "发送失败：\(result.error ?? "未知错误")"
                        }
                        isTesting = false
                    }
                } label: {
                    HStack {
                        Label(isTesting ? "发送中…" : "保存并发送测试推送", systemImage: "paperplane")
                        if isTesting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(isTesting || deviceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Bark 离线推送")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    Task {
                        let ok = await saveCurrentSettings()
                        if ok { statusMessage = "Bark 推送配置已同步到电脑。" }
                    }
                }
            }
        }
        .onAppear {
            loadFromStore()
        }
        .task {
            await store.refreshNotificationSettings()
            loadFromStore()
        }
    }

    private func loadFromStore() {
        guard let bark = store.notificationSettings?.bark else { return }
        enabled = bark.enabled
        serverUrl = bark.serverUrl.isEmpty ? "https://api.day.app" : bark.serverUrl
        deviceKey = bark.deviceKey
        group = bark.group.isEmpty ? "Antigravity" : bark.group
        sound = bark.sound
        notifyOnApproval = bark.notifyOnApproval
        notifyOnTaskStopped = bark.notifyOnTaskStopped
        notifyOnQuestion = bark.notifyOnQuestion
        notifyOnError = bark.notifyOnError
    }

    private func applyQuickUrl(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host
        else { return }
        let pathParts = url.path.split(separator: "/").map(String.init)
        guard let key = pathParts.first, !key.isEmpty else { return }
        var base = "\(scheme)://\(host)"
        if let port = url.port { base += ":\(port)" }
        serverUrl = base
        deviceKey = key
    }

    private func saveCurrentSettings() async -> Bool {
        let config = NotificationSettings(
            bark: BarkNotificationConfig(
                enabled: enabled,
                serverUrl: serverUrl.trimmingCharacters(in: .whitespacesAndNewlines),
                deviceKey: deviceKey.trimmingCharacters(in: .whitespacesAndNewlines),
                group: group.trimmingCharacters(in: .whitespacesAndNewlines),
                sound: sound.trimmingCharacters(in: .whitespacesAndNewlines),
                notifyOnApproval: notifyOnApproval,
                notifyOnTaskStopped: notifyOnTaskStopped,
                notifyOnQuestion: notifyOnQuestion,
                notifyOnError: notifyOnError
            )
        )
        let ok = await store.saveNotificationSettings(config)
        if !ok {
            statusMessage = store.lastError ?? "保存失败"
        }
        return ok
    }
}

extension ApprovalStore {
    var agents: AgentPreferences { activeProfile?.agentPreferences ?? AgentPreferences() }
}

extension AgentProvider {
    var agentName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .deepseek: "DeepSeek"
        case .claude: "Claude Code"
        }
    }
}

private struct AgentSettingsView: View {
    @Bindable var store: ApprovalStore
    let profileID: String

    private func binding<T>(_ read: @escaping (AgentPreferences) -> T,
                            _ write: @escaping (inout AgentPreferences, T) -> Void) -> Binding<T> {
        Binding {
            read(store.savedProfiles.first { $0.id == profileID }?.agentPreferences ?? AgentPreferences())
        } set: { value in
            guard var profile = store.savedProfiles.first(where: { $0.id == profileID }) else { return }
            var preferences = profile.agentPreferences ?? AgentPreferences()
            write(&preferences, value)
            profile.agentPreferences = preferences
            store.updateProfile(profile)
        }
    }

    var body: some View {
        Form {
            if let profile = store.savedProfiles.first(where: { $0.id == profileID }) {
                let agents = profile.agentPreferences ?? AgentPreferences()
                Section {
                    ForEach(AgentProvider.allCases, id: \.self) { agent in
                        Toggle(agent.agentName, isOn: binding({ $0.enabled.contains(agent) }, {
                            $0.setEnabled($1, for: agent)
                        }))
                        .disabled(agents.enabled == [agent])
                    }
                } header: {
                    Text(profile.displayName)
                } footer: {
                    Text("至少保留一个 Agent。隐藏只影响本机显示，重新启用后可查看历史会话。")
                }
                Section("新建会话") {
                    Picker("默认 Agent", selection: binding({ $0.defaultProvider }, { $0.preferred = $1 })) {
                        ForEach(agents.enabled, id: \.self) { Text($0.agentName).tag($0) }
                    }
                    ForEach(agents.enabled, id: \.self) { agent in
                        if agent == .claude {
                            LabeledContent(agent.agentName, value: "CLI")
                        } else if agent == .deepseek {
                            LabeledContent(agent.agentName, value: "Harness CLI")
                        } else {
                            Picker(agent.agentName, selection: binding({ $0.cli.contains(agent) }, { prefs, useCLI in
                                if useCLI { prefs.cli.insert(agent) } else { prefs.cli.remove(agent) }
                            })) {
                                Text("桌面").tag(false)
                                Text("CLI").tag(true)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Agent 管理")
    }
}
