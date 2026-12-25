import SwiftUI
import AntigravityRemoteShared

struct ApprovalsView: View {
    @Bindable var store: ApprovalStore
    @Binding var selectedTab: Int
    var onOpenConversation: (String) -> Void = { _ in }
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var showHistory = false
    @State private var denyingApproval: ApprovalRequest?
    @State private var denyReason = ""

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    var body: some View {
        NavigationStack {
            List {
                statusHeaderSection

                if let error = store.lastError {
                    Section {
                        HStack(alignment: .top, spacing: 10) {
                            Label(error, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .font(.footnote)
                            Spacer(minLength: 8)
                            Button("重试") {
                                Task { await store.refreshAll() }
                            }
                            .font(.caption.weight(.semibold))
                            .buttonStyle(.borderless)
                            Button {
                                store.clearError()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭错误提示")
                        }
                    }
                }

                if !store.pendingQuestions.isEmpty {
                    Section("远程确认（MCP）") {
                        ForEach(store.pendingQuestions) { question in
                            RemoteQuestionCard(question: question) { option, freeText in
                                await store.answerQuestion(
                                    id: question.id,
                                    selectedOption: option,
                                    freeText: freeText
                                )
                            }
                        }
                    }
                }

                Section("待审批 (\(store.pendingApprovals.count))") {
                    if store.pendingApprovals.isEmpty {
                        ContentUnavailableView(
                            "暂无待审批操作",
                            systemImage: "checkmark.seal",
                            description: Text(store.mode == .remote ? "当前处于离开模式，高危或写操作将实时推送到此处。" : "当前处于在桌模式，审批会直接回到 电脑桌面。")
                        )
                    } else {
                        ForEach(store.pendingApprovals) { approval in
                            ApprovalCardView(
                                approval: approval,
                                isBusy: store.inFlightApprovalIds.contains(approval.id),
                                onApprove: { remember in
                                    Task {
                                        _ = await store.decide(
                                            approvalId: approval.id,
                                            decision: .allow,
                                            reason: "Approved on iPhone",
                                            rememberRule: remember
                                        )
                                    }
                                },
                                onDenyTap: {
                                    denyingApproval = approval
                                    denyReason = ""
                                },
                                onDefer: {
                                    Task {
                                        _ = await store.decide(
                                            approvalId: approval.id,
                                            decision: .ask,
                                            reason: "Deferred to desktop from iPhone"
                                        )
                                    }
                                },
                                onOpenConversation: approval.conversationId.isEmpty ? nil : {
                                    onOpenConversation(approval.conversationId)
                                }
                            )
                            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                        }
                    }
                }

                Section {
                    DisclosureGroup("最近审批记录 (\(store.recentApprovals.count))", isExpanded: $showHistory) {
                        if store.recentApprovals.isEmpty {
                            Text("暂无历史记录")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(store.recentApprovals) { item in
                                let badge = approvalStatusBadge(item.status)
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(item.toolName)
                                                .font(.subheadline.bold())
                                            if let title = item.conversationTitle, !title.isEmpty {
                                                Text("· \(title)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.tertiary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Text(item.redactedPreview)
                                            .font(.caption.monospaced())
                                            .lineLimit(2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(badge.label)
                                        .font(.caption2.bold())
                                        .foregroundStyle(badge.color)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(badge.color.opacity(0.14), in: Capsule())
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    if !item.conversationId.isEmpty {
                                        onOpenConversation(item.conversationId)
                                    }
                                }
                            }
                        }
                    }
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
            .refreshable {
                await store.refreshAll()
            }
            .alert("拒绝执行", isPresented: Binding(
                get: { denyingApproval != nil },
                set: { if !$0 { denyingApproval = nil } }
            )) {
                TextField("可选拒绝原因", text: $denyReason)
                Button("取消", role: .cancel) { denyingApproval = nil }
                Button("确认拒绝", role: .destructive) {
                    if let target = denyingApproval {
                        let reason = denyReason.isEmpty ? "Denied on iPhone" : denyReason
                        Task {
                            _ = await store.decide(approvalId: target.id, decision: .deny, reason: reason)
                        }
                    }
                    denyingApproval = nil
                }
            } message: {
                Text(denyingApproval?.redactedPreview ?? "")
            }
        }
    }

    private var statusHeaderSection: some View {
        Section {
            HStack(spacing: 12) {
                Circle()
                    .fill(connectionColor)
                    .frame(width: 10, height: 10)
                if store.savedProfiles.count > 1 {
                    Menu {
                        ForEach(store.savedProfiles) { profile in
                            Button {
                                if store.activeProfile?.id != profile.id {
                                    store.connect(profile: profile)
                                }
                            } label: {
                                if store.activeProfile?.id == profile.id {
                                    Label(profile.displayName, systemImage: "checkmark")
                                } else {
                                    Text(profile.displayName)
                                }
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(store.activeDisplayName)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(connectionDescription)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.activeDisplayName)
                            .font(.headline)
                        Text(connectionDescription)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("模式", selection: Binding(
                    get: { store.mode },
                    set: { newMode in
                        Task { await store.switchMode(newMode) }
                    }
                )) {
                    Text("在桌").tag(RemoteMode.desk)
                    Text("离开").tag(RemoteMode.remote)
                }
                .pickerStyle(.segmented)
                .frame(width: 124)
                .disabled(store.activeProfile == nil)
            }

            if let rules = store.rules {
                Toggle(isOn: Binding(
                    get: { rules.autoApproveSafe },
                    set: { enabled in
                        Task { _ = await store.setAutoApproveSafe(enabled) }
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("自动审批（仅拦截高危命令）", systemImage: "bolt.shield.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(rules.autoApproveSafe ? .indigo : .primary)
                        Text(rules.autoApproveSafe
                             ? "已开启：仅 rm / sudo / force push / reset --hard 等高危命令需要审批"
                             : "已关闭：普通写操作与未加白命令会推送到此处审批")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(.indigo)
            }
        }
    }

    private var connectionColor: Color {
        if store.isEffectivelyConnected { return .green }
        switch store.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        }
    }

    private var connectionDescription: String {
        if store.isEffectivelyConnected {
            let endpoint = store.effectiveConnectedEndpoint ?? store.activeProfile?.lanHost ?? ""
            return endpoint.isEmpty
                ? "\(store.connectionChannelLabel) 已连接"
                : "\(store.connectionChannelLabel) 已连接 · \(endpoint)"
        }
        switch store.connectionState {
        case let .connected(endpoint):
            return "\(store.connectionChannelLabel) 已连接 · \(endpoint)"
        case .connecting:
            return "正在连接电脑 Bridge…"
        case let .reconnecting(attempt):
            return "重连中（第 \(attempt) 次）…"
        case .disconnected:
            return store.activeProfile == nil ? "前往「设置」配对电脑" : "已断开连接"
        }
    }
    private func approvalStatusBadge(_ status: ApprovalStatus) -> (label: String, color: Color) {
        switch status {
        case .pending: return ("待审批", .orange)
        case .approved: return ("已批准", .green)
        case .denied: return ("已拒绝", .red)
        case .deferredToMac: return ("交回电脑", .blue)
        case .expired: return ("已超时", .secondary)
        }
    }
}

struct ApprovalCardView: View {
    let approval: ApprovalRequest
    let isBusy: Bool
    let onApprove: (Bool) -> Void
    let onDenyTap: () -> Void
    let onDefer: () -> Void
    var onOpenConversation: (() -> Void)? = nil

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var showFullArgs = false

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = max(0, approval.expiresAt.timeIntervalSince(context.date))
            let total = max(1, approval.expiresAt.timeIntervalSince(approval.createdAt))
            let progress = min(1, max(0, remaining / total))

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(approval.toolName, systemImage: toolIcon)
                        .font(.subheadline.bold())
                    Spacer()
                    Text(approval.riskLevel.rawValue.uppercased())
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(riskColor.opacity(0.18), in: Capsule())
                        .foregroundStyle(riskColor)
                    Text("\(Int(ceil(remaining)))s")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                if let onOpenConversation {
                    Button(action: onOpenConversation) {
                        HStack(spacing: 5) {
                            Image(systemName: "bubble.left.and.text.bubble.right")
                                .font(.caption2)
                            Text((approval.conversationTitle?.isEmpty == false ? approval.conversationTitle! : "查看所属会话"))
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("查看上下文")
                                .font(.caption2.weight(.semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                } else if let title = approval.conversationTitle, !title.isEmpty {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                Text(approval.redactedPreview)
                    .font(.footnote.monospaced())
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(palette.border, lineWidth: 0.7)
                    )

                ProgressView(value: progress)
                    .tint(remaining < 20 ? .red : riskColor)

                DisclosureGroup("查看完整参数与工作目录", isExpanded: $showFullArgs) {
                    VStack(alignment: .leading, spacing: 6) {
                        if let cwd = approval.cwd {
                            Text("cwd: \(cwd)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(JSONValue.object(approval.args).prettyPrinted)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                    .padding(.top, 4)
                }
                .font(.caption)

                HStack(spacing: 8) {
                    Button {
                        onApprove(false)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                            Text("批准")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.green, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Approve 批准")

                    Button(role: .destructive) {
                        onDenyTap()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .bold))
                            Text("拒绝")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.red, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Deny 拒绝")

                    Button {
                        onDefer()
                    } label: {
                        Text("电脑")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .opacity(isBusy || remaining <= 0 ? 0.45 : 1)
                .disabled(isBusy || remaining <= 0)

                if remaining <= 0 {
                    Label("已超时，已自动交回电脑端处理", systemImage: "clock.badge.exclamationmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                } else {
                    Button("放行并记住此规则") {
                        onApprove(true)
                    }
                    .font(.caption)
                    .disabled(isBusy)
                }
            }
            .padding(10)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(approval.riskLevel == .high ? Color.red.opacity(0.6) : Color.clear, lineWidth: 1.5)
            )
        }
    }

    private var riskColor: Color {
        switch approval.riskLevel {
        case .low: .green
        case .medium: .orange
        case .high: .red
        }
    }

    private var toolIcon: String {
        if approval.toolName.contains("command") { return "terminal" }
        if approval.toolName.contains("write") || approval.toolName.contains("edit") { return "doc.text" }
        return "wrench.and.screwdriver"
    }
}

struct RemoteQuestionCard: View {
    let question: RemoteQuestion
    let onAnswer: (String?, String?) async -> Bool
    @State private var freeText = ""
    @State private var isSubmitting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(question.question)
                .font(.subheadline.bold())
            ForEach(question.options, id: \.self) { option in
                Button {
                    guard !isSubmitting else { return }
                    isSubmitting = true
                    Task {
                        _ = await onAnswer(option, nil)
                        isSubmitting = false
                    }
                } label: {
                    Text(option)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isSubmitting)
            }
            if question.allowFreeText {
                HStack {
                    TextField("自定义回复…", text: $freeText)
                        .textFieldStyle(.roundedBorder)
                        .disabled(isSubmitting)
                    Button(isSubmitting ? "发送中…" : "发送") {
                        let text = freeText.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty, !isSubmitting else { return }
                        isSubmitting = true
                        Task {
                            let ok = await onAnswer(nil, text)
                            if ok && freeText.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                                freeText = ""
                            }
                            isSubmitting = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSubmitting || freeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
