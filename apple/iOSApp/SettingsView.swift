import SwiftUI
import AntigravityRemoteShared

struct SettingsView: View {
    @Bindable var store: ApprovalStore
    @Bindable var discovery: BonjourDiscovery
    var watchBridge: PhoneWatchBridge

    @State private var showPairingSheet = false
    @State private var editingTailscaleProfile: HostProfile?
    @State private var tailscaleHostDraft = ""

    var body: some View {
        NavigationStack {
            List {
                Section("已绑定 Mac") {
                    if store.savedProfiles.isEmpty {
                        Text("尚未绑定任何 Mac。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(store.savedProfiles) { profile in
                            HStack {
                                Button {
                                    store.connect(profile: profile)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(profile.hostName)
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
                                        Text("LAN: \(profile.lanHost):\(profile.port)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                        if let ts = profile.tailscaleHost, !ts.isEmpty {
                                            Text("Tailscale: \(ts):\(profile.port)")
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.blue)
                                        }
                                    }
                                }
                                Spacer()
                                Button {
                                    editingTailscaleProfile = profile
                                    tailscaleHostDraft = profile.tailscaleHost ?? ""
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
                        Label("添加 / 配对 Mac", systemImage: "qrcode.viewfinder")
                    }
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

                Section("Apple Watch 同步") {
                    HStack {
                        Text("配对状态")
                        Spacer()
                        Text(watchBridge.isPaired ? (watchBridge.isWatchAppInstalled ? "已安装 Watch App" : "未安装 Watch App") : "未配对 Apple Watch")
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

                Section("局域网与后台说明") {
                    Text("纯局域网无 APNs 模式下，iPhone 退入后台约 30 秒后系统可能挂起 WebSocket；长时间锁屏后抬腕打开 Watch App 时，手表会直接连局域网拉取待审批列表。外出脱离 Wi-Fi 时可在 Mac 条目中配置 Tailscale IP 自动回退。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showPairingSheet) {
                PairingSheetView(store: store, discovery: discovery)
            }
            .alert("配置 Tailscale 备用地址", isPresented: Binding(
                get: { editingTailscaleProfile != nil },
                set: { if !$0 { editingTailscaleProfile = nil } }
            )) {
                TextField("例如 100.64.x.y", text: $tailscaleHostDraft)
                    .autocorrectionDisabled()
                Button("取消", role: .cancel) { editingTailscaleProfile = nil }
                Button("保存") {
                    if var profile = editingTailscaleProfile {
                        let cleaned = tailscaleHostDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                        profile.tailscaleHost = cleaned.isEmpty ? nil : cleaned
                        store.updateProfile(profile)
                    }
                    editingTailscaleProfile = nil
                }
            } message: {
                Text("局域网不可达时将自动切换到此 Tailscale 私网地址。")
            }
        }
    }
}

struct PairingSheetView: View {
    @Bindable var store: ApprovalStore
    @Bindable var discovery: BonjourDiscovery
    @Environment(\.dismiss) private var dismiss

    @State private var host = ""
    @State private var portText = "18765"
    @State private var pairCode = ""
    @State private var deviceName = "My iPhone"
    @State private var useTLS = false
    @State private var tlsFingerprint: String?
    @State private var showQRScanner = false
    @State private var isPairing = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("扫码配对（推荐）") {
                    Button {
                        showQRScanner = true
                    } label: {
                        Label("扫描 Mac 端二维码", systemImage: "qrcode.viewfinder")
                    }
                }

                Section("局域网自动发现 (_agyremote._tcp)") {
                    if discovery.discoveredBridges.isEmpty {
                        HStack {
                            ProgressView()
                            Text("正在扫描局域网中的 Mac…")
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

                Section("手动输入 / 核对参数") {
                    TextField("Mac IP 或 Tailscale IP", text: $host)
                        .autocorrectionDisabled()
                    TextField("端口（默认 18765）", text: $portText)
                        .keyboardType(.numberPad)
                    TextField("6 位动态配对码", text: $pairCode)
                        .keyboardType(.numberPad)
                    TextField("设备名称", text: $deviceName)
                    Toggle("启用 LAN TLS（自签证书）", isOn: $useTLS)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("配对 Mac")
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
                    if let uri = PairingURI.parse(scanned) {
                        host = uri.host
                        portText = String(uri.port)
                        pairCode = uri.code
                        if let tls = uri.tlsFingerprint, !tls.isEmpty {
                            useTLS = true
                            tlsFingerprint = tls
                        }
                    } else {
                        errorMessage = "无法识别配对二维码，请扫描 Mac 端 LAN Remote 二维码。"
                    }
                }
            }
        }
    }

    private func performPairing() {
        guard let port = Int(portText), (1...65535).contains(port) else {
            errorMessage = "端口号无效"
            return
        }
        isPairing = true
        errorMessage = nil
        Task {
            do {
                let response = try await LanBridgeClient.pair(
                    host: host.trimmingCharacters(in: .whitespacesAndNewlines),
                    port: port,
                    useTLS: useTLS,
                    tlsFingerprint: tlsFingerprint,
                    pairCode: pairCode.trimmingCharacters(in: .whitespacesAndNewlines),
                    deviceName: deviceName.isEmpty ? "iPhone" : deviceName,
                    deviceType: "ios",
                    devicePublicId: UUID().uuidString
                )
                let profile = HostProfile(
                    id: response.bridgeId,
                    hostName: response.hostName,
                    lanHost: host.trimmingCharacters(in: .whitespacesAndNewlines),
                    tailscaleHost: nil,
                    port: port,
                    deviceId: response.deviceId,
                    deviceToken: response.deviceToken,
                    useTLS: useTLS,
                    tlsFingerprint: tlsFingerprint,
                    lastConnectedAt: Date()
                )
                store.addAndConnect(profile: profile)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
            isPairing = false
        }
    }
}

struct RulesEditorView: View {
    @Bindable var store: ApprovalStore
    @State private var respectHostTurboMode = true
    @State private var autoAllowReadOnly = true
    @State private var allowText = ""
    @State private var denyText = ""
    @State private var highRiskText = ""
    @State private var statusMessage: String?

    var body: some View {
        Form {
            Section("基础策略") {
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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    let current = store.rules
                    let updated = ApprovalRules(
                        autoAllowReadOnly: autoAllowReadOnly,
                        respectHostTurboMode: respectHostTurboMode,
                        readOnlyTools: current?.readOnlyTools ?? [],
                        allowCommandPatterns: splitLines(allowText),
                        denyCommandPatterns: splitLines(denyText),
                        highRiskPatterns: splitLines(highRiskText),
                        projectOverrides: current?.projectOverrides ?? [:]
                    )
                    Task {
                        let ok = await store.saveRules(updated)
                        statusMessage = ok ? "规则已同步到 Mac。" : (store.lastError ?? "保存失败")
                    }
                }
            }
        }
        .onAppear {
            if let rules = store.rules {
                respectHostTurboMode = rules.respectHostTurboMode
                autoAllowReadOnly = rules.autoAllowReadOnly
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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    Task {
                        let ok = await saveCurrentSettings()
                        if ok { statusMessage = "Bark 推送配置已同步到 Mac。" }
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
