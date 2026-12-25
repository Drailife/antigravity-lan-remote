import SwiftUI
import PhotosUI
import UIKit
import AntigravityRemoteShared

// MARK: - Conversation Detail View

private struct ConversationShortcut: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.6))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
    }
}

struct PendingImagePreviewTarget: Identifiable {
    let id: UUID
    let image: UIImage
}

struct ConversationDetailView: View {
    @Bindable var store: ApprovalStore
    @Bindable var draftStore: ChatDraftStore
    let conversation: ConversationSummary
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var composerFocused: Bool
    @State private var pendingPrompt: String?
    private let bgStore = ChatBackgroundStore.shared

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    private func editPrompt(_ text: String) {
        if !currentDraft.text.isEmpty && currentDraft.text != text {
            pendingPrompt = text
            return
        }
        draftTextBinding.wrappedValue = text
        composerFocused = true
    }

    @ViewBuilder private var resumeActions: some View {
        if store.stoppedByUser.contains(conversation.id), liveConversation.runState == .idle {
            HStack {
                Text("已停止").foregroundStyle(.secondary)
                Spacer()
                if let last = store.transcriptsByConversation[conversation.id]?.last(where: {
                    $0.role == .user && $0.kind == .text && !$0.text.isEmpty
                }) {
                    Button("修改提示词") { editPrompt(cleanMessageForCopy(last.text)) }
                }
                Button("继续") {
                    sendDraft(mode: nil, continueOnly: true)
                }
                .disabled(!store.canAttemptSend || openingThread || hasPendingPhotos)
            }
            .font(.subheadline)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(isSending)
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
    }

    @State private var selectedModel = ""
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var photoLoader = DraftPhotoLoader()
    @State private var showPhotoPicker = false
    @State private var screenshotsOnly = false
    @State private var showCameraPicker = false
    @State private var previewingPendingImage: PendingImagePreviewTarget?
    @State private var actionError: String?
    @State private var confirmRestart = false
    @State private var branch: ConversationSummary?
    @State private var confirmBranch = false
    @State private var branchAnswer: TranscriptItem?
    @State private var excerptAnswer: TranscriptItem?
    @State private var openingThread = false
    @State private var resumed = false
    @State private var confirmTakeover = false
    @State private var takeoverTurn: String?
    @State private var isCancelling = false
    @State private var confirmStop = false
    @State private var stopTurn: String?
    @State private var claudePermissionMode: ClaudePermissionMode = .acceptEdits
    @State private var updatingPermission = false
    private var delivery: FollowupMode? { liveConversation.followupMode }

    private var permissionPillTitle: String {
        if conversation.effectiveProvider == .claude {
            return claudePermissionMode.shortLabel
        }
        if store.mode == .desk { return "桌面" }
        if conversation.effectiveProvider == .antigravity,
           store.hostTurboMode,
           (store.rules?.respectHostTurboMode ?? true) {
            return "Turbo"
        }
        if store.rules?.autoApproveSafe == true { return "Auto" }
        return "审批"
    }

    private var permissionPillTint: Color {
        if conversation.effectiveProvider == .claude {
            switch claudePermissionMode {
            case .acceptEdits: return .green
            case .default: return .indigo
            case .plan: return .purple
            case .dontAsk: return .orange
            }
        }
        if store.mode == .desk { return .secondary }
        if conversation.effectiveProvider == .antigravity,
           store.hostTurboMode,
           (store.rules?.respectHostTurboMode ?? true) {
            return .orange
        }
        if store.rules?.autoApproveSafe == true { return .green }
        return .indigo
    }

    private func applyBridgeApprovalPreset(mode: RemoteMode, autoApproveSafe: Bool? = nil) {
        guard !updatingPermission else { return }
        updatingPermission = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            if store.mode != mode {
                await store.switchMode(mode)
            }
            if let autoApproveSafe, store.rules?.autoApproveSafe != autoApproveSafe {
                _ = await store.setAutoApproveSafe(autoApproveSafe)
            }
            updatingPermission = false
        }
    }

    @ViewBuilder
    private var permissionCapsule: some View {
        CompactPopoverButton(
            arrowEdge: .bottom,
            width: 214,
            disabled: updatingPermission || !store.canAttemptSend
        ) { dismiss, _ in
            if conversation.effectiveProvider == .claude {
                CompactMenuSectionHeader("Claude Code 权限模式")
                ForEach(ClaudePermissionMode.allCases) { mode in
                    CompactMenuRow(
                        mode.shortLabel,
                        subtitle: mode.detailLabel,
                        isSelected: claudePermissionMode == mode,
                        tint: .orange
                    ) {
                        claudePermissionMode = mode
                        dismiss()
                    }
                }
                CompactMenuDivider()
                CompactMenuSectionHeader("远程审批桥接")
                bridgeApprovalMenuItems(dismiss: dismiss)
            } else {
                CompactMenuSectionHeader(
                    conversation.effectiveProvider == .antigravity
                        ? (store.hostTurboMode ? "桌面端 Antigravity：Turbo" : "桌面端 Antigravity：标准")
                        : "远程审批策略"
                )
                bridgeApprovalMenuItems(dismiss: dismiss)
                if conversation.effectiveProvider == .antigravity, let rules = store.rules {
                    CompactMenuDivider()
                    CompactMenuRow(
                        "跟随桌面 Turbo",
                        subtitle: "桌面 Turbo 时不弹窗",
                        isSelected: rules.respectHostTurboMode,
                        tint: permissionPillTint
                    ) {
                        dismiss()
                        Task { _ = await store.setRespectHostTurboMode(!rules.respectHostTurboMode) }
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: store.mode == .desk ? "shield.slash" : "shield.lefthalf.filled")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(permissionPillTitle)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(permissionPillTint.opacity(0.13), in: Capsule())
            .overlay(Capsule().stroke(permissionPillTint.opacity(0.28), lineWidth: 0.6))
            .foregroundStyle(permissionPillTint)
        }
        .accessibilityLabel("权限与审批模式：\(permissionPillTitle)")
    }

    @ViewBuilder
    private func bridgeApprovalMenuItems(dismiss: @escaping () -> Void) -> some View {
        let isAuto = store.mode == .remote && store.rules?.autoApproveSafe == true
        let isStrict = store.mode == .remote && store.rules?.autoApproveSafe != true
        let isDesk = store.mode == .desk

        CompactMenuRow("Auto", subtitle: "仅拦截高危与跨目录", isSelected: isAuto, tint: .green) {
            dismiss()
            applyBridgeApprovalPreset(mode: .remote, autoApproveSafe: true)
        }
        CompactMenuRow("严格审批", subtitle: "非白名单均弹窗", isSelected: isStrict, tint: .orange) {
            dismiss()
            applyBridgeApprovalPreset(mode: .remote, autoApproveSafe: false)
        }
        CompactMenuRow("桌面模式", subtitle: "交回 Mac 处理", isSelected: isDesk, tint: .secondary) {
            dismiss()
            applyBridgeApprovalPreset(mode: .desk)
        }
    }

    private func triggerStop() {
        let id = liveConversation.id
        guard liveConversation.canStopTask, !isCancelling else { return }
        let expectedTurn = liveConversation.desktopTurn
        guard stopTurn == expectedTurn else {
            actionError = "轮次已变更，请重新确认"
            return
        }
        isCancelling = true
        actionError = nil
        Task {
            let ok = await store.cancelConversation(id: id, expectedTurnId: expectedTurn)
            isCancelling = false
            if !ok { actionError = store.lastError ?? "未能停止任务，请刷新后重试" }
        }
    }
    @State private var scrollToBottomTrigger = 0
    @State private var showQuotaSheet = false
    @State private var showInlineQuota = false
    @State private var showProjectFiles = false
    @State private var showThemeGallery = false
    @State private var showBubbleGallery = false
    @State private var showRenameAlert = false
    @State private var renameDraft = ""
    @State private var projectFilesTab: ProjectBrowserTab = .files
    @State private var showSkillPicker = false
    @State private var insertedSkill: SkillOption?

    private var activeQuotaAlert: ActiveModelQuotaAlert? {
        quotaAlertFor(
            provider: conversation.effectiveProvider,
            selectedModelId: selectedModel,
            usage: store.quotaUsage
        )
    }

    private var hostId: String? {
        store.activeProfile?.id
    }

    private var currentDraft: ConversationDraft {
        draftStore.draft(hostId: hostId, conversationId: conversation.id)
    }

    private var draftTextBinding: Binding<String> {
        Binding(
            get: { draftStore.draft(hostId: hostId, conversationId: conversation.id).text },
            set: { draftStore.setText($0, hostId: hostId, conversationId: conversation.id) }
        )
    }

    private var pendingImages: [PendingDraftImage] {
        currentDraft.images
    }

    private var hasPendingPhotos: Bool {
        photoLoader.loadingPhotoCount > 0 || !photoPickerItems.isEmpty
    }

    private func resetPhotoLoading() {
        photoLoader.cancel()
        photoLoader = DraftPhotoLoader()
        photoPickerItems = []
    }

    private var isSending: Bool {
        currentDraft.isSending
    }

    private var sendUnavailableReason: String? {
        unavailableReason(for: liveConversation, store: store)
    }

    private var sendStatusText: String {
        if let reason = sendUnavailableReason { return reason }
        if isSending { return "正在发送…" }
        if liveConversation.runState != .idle {
            return conversation.codexDesktop == true
                ? "执行中 · 支持立即引导"
                : "执行中 · 请使用运行操作，或编辑草稿等待结束"
        }
        return "已连接 · 可尝试发送（登录及网络状态以发送结果为准）"
    }

    private var liveConversation: ConversationSummary {
        store.conversations.first(where: { $0.id == conversation.id }) ?? conversation
    }

    private var modelOptions: [ModelOption] {
        switch conversation.effectiveProvider {
        case .codex: store.availableModels.codex.filter { conversation.codexDesktop == false || !$0.id.hasSuffix(":fast") }
        case .claude: store.availableModels.effectiveClaude
        case .antigravity: store.availableModels.antigravity
        case .deepseek: store.availableModels.effectiveDeepSeek
        }
    }

    private var modelFamilies: [ModelFamilyGroup] {
        groupModelFamilies(modelOptions)
    }

    private var activeModelSelection: (family: ModelFamilyGroup, variant: ModelEffortVariant)? {
        resolveModelSelection(id: selectedModel, in: modelFamilies)
    }

    private var selectedFamilyLabel: String {
        if modelOptions.isEmpty { return "刷新模型" }
        if selectedModel.isEmpty { return "选择模型" }
        return activeModelSelection?.family.name ?? "请重选模型"
    }

    private func applyModelSelection(_ newModelId: String) {
        guard !newModelId.isEmpty, newModelId != selectedModel else { return }
        selectedModel = newModelId
        ModelPreferenceStore.setModel(newModelId, forConversation: conversation.id)
        ModelPreferenceStore.setLastModel(newModelId, forProvider: conversation.effectiveProvider)
        let noticeText = "已切换模型为 \(formattedModelDisplayName(id: newModelId, options: modelOptions))"
        store.appendLocalNotice(conversationId: conversation.id, text: noticeText)
        scrollToBottomTrigger += 1
    }

    private func openDesktopSession(fork: Bool, turnId: String? = nil) {
        guard !openingThread, !isSending else { return }
        let host = hostId
        openingThread = true
        actionError = nil
        Task {
            defer { openingThread = false }
            let result = await store.openDesktopSession(id: conversation.id, fork: fork, turnId: turnId)
            guard host == hostId else { return }
            guard let result else {
                actionError = store.lastError ?? "未能连接桌面会话"
                return
            }
            if !fork {
                resumed = true
                return
            }
            let draft = currentDraft
            if turnId == nil && !draftStore.draft(hostId: host, conversationId: result.id).hasContent {
                draftStore.setText(draft.text, hostId: host, conversationId: result.id)
                draftStore.appendImages(draft.images, hostId: host, conversationId: result.id)
            }
            if activeModelSelection != nil {
                ModelPreferenceStore.setModel(selectedModel, forConversation: result.id)
            }
            branch = result
        }
    }

    private func sendDraft(mode: FollowupMode?, continueOnly: Bool = false) {
        let snapshotHost = hostId
        let snapshotConv = conversation.id
        let text = continueOnly ? "请从上次停止的地方继续。" : currentDraft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagesToSend = continueOnly ? [] : pendingImages
        guard !text.isEmpty || !imagesToSend.isEmpty, !isSending, !hasPendingPhotos, store.canAttemptSend else { return }
        guard let modelToUse = activeModelSelection?.variant.option.id else {
            actionError = modelOptions.isEmpty ? "未获取到模型，请点击刷新模型" : "请先选择可用模型"
            return
        }
        ModelPreferenceStore.setModel(modelToUse, forConversation: snapshotConv)
        draftStore.setSending(true, hostId: snapshotHost, conversationId: snapshotConv)
        actionError = nil
        let expectedTurn: String? = switch mode {
        case .steer: liveConversation.desktopTurn
        case .takeover: takeoverTurn
        default: nil
        }
        Task {
            var uploaded: [TranscriptImage] = []
            for img in imagesToSend {
                guard store.activeProfile?.id == snapshotHost else {
                    draftStore.setSending(false, hostId: snapshotHost, conversationId: snapshotConv)
                    return
                }
                if let item = await store.uploadMedia(
                    data: img.jpegData,
                    mimeType: "image/jpeg",
                    conversationId: snapshotConv
                ) {
                    uploaded.append(item)
                } else {
                    actionError = store.lastError ?? "图片上传失败"
                    draftStore.setSending(false, hostId: snapshotHost, conversationId: snapshotConv)
                    return
                }
            }
            guard store.activeProfile?.id == snapshotHost else {
                draftStore.setSending(false, hostId: snapshotHost, conversationId: snapshotConv)
                return
            }
            let ok = await store.sendMessage(
                conversationId: snapshotConv,
                text: text,
                model: modelToUse,
                images: uploaded,
                delivery: mode,
                expectedTurnId: expectedTurn,
                permissionMode: conversation.effectiveProvider == .claude ? claudePermissionMode.rawValue : nil
            )
            if ok && continueOnly {
                draftStore.setSending(false, hostId: snapshotHost, conversationId: snapshotConv)
                scrollToBottomTrigger += 1
            } else if ok {
                draftStore.clearSentSnapshot(
                    sentText: text,
                    sentImageIds: Set(imagesToSend.map(\.id)),
                    hostId: snapshotHost,
                    conversationId: snapshotConv
                )
                scrollToBottomTrigger += 1
            } else {
                actionError = store.lastError ?? "发送失败"
                draftStore.setSending(false, hostId: snapshotHost, conversationId: snapshotConv)
            }
        }
    }

    @ViewBuilder private var deliveryBar: some View {
        if liveConversation.runState == .running || liveConversation.runState == .waitingApproval {
            HStack {
                if delivery == .steer {
                    Label("立即引导", systemImage: "arrow.up.circle")
                    Spacer()
                    if let turn = liveConversation.desktopTurn {
                        Button("停止并接管", role: .destructive) {
                            takeoverTurn = turn
                            confirmTakeover = true
                        }
                        .disabled(!currentDraft.hasContent || isSending || hasPendingPhotos || !store.canAttemptSend)
                        .confirmationDialog("中断桌面当前任务，立即在原会话发送草稿？", isPresented: $confirmTakeover, titleVisibility: .visible) {
                            Button("停止并接管", role: .destructive) {
                                guard takeoverTurn == liveConversation.desktopTurn else {
                                    actionError = "轮次已变更，请重新确认"
                                    return
                                }
                                sendDraft(mode: .takeover)
                            }
                            Button("取消", role: .cancel) {}
                        } message: {
                            Text("已执行的操作不会撤销。未确认中断时将保留草稿。")
                        }
                    } else {
                        Text("沿用当前模型和强度")
                    }
                } else if delivery == .append {
                    Label("运行中可追加", systemImage: "text.badge.plus")
                    Spacer()
                    Text("无输入时右侧为停止")
                } else if delivery == .restart {
                    Label("停止后继续", systemImage: "arrow.clockwise")
                    Spacer()
                    Text("发送前会确认中断当前任务")
                } else {
                    Text("可先编辑草稿，任务结束后请手动发送")
                    Spacer()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ConversationRunningBanner(store: store, conversation: conversation, actionError: $actionError)
            deliveryBar

            if let actionError, !actionError.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(actionError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                    Spacer()
                    Button("关闭") { self.actionError = nil }
                        .font(.caption2)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.red.opacity(0.08))
            }

            ConversationApprovalBanner(store: store, conversationId: conversation.id)

            if let alert = activeQuotaAlert {
                HStack(spacing: 8) {
                    Image(systemName: alert.isExhausted ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(alert.isExhausted ? .red : .orange)
                    let resetSuffix = alert.resetHint.map { "（\($0) 刷新）" } ?? ""
                    Text(alert.isExhausted
                         ? "\(alert.poolName) \(alert.windowLabel)额度已用完\(resetSuffix)，请切换其他模型"
                         : "\(alert.poolName) \(alert.windowLabel)仅剩 \(alert.remainingPercent)%\(resetSuffix)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(alert.isExhausted ? .red : .orange)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button("查看额度") {
                        showQuotaSheet = true
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(alert.isExhausted ? .red : .orange)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background((alert.isExhausted ? Color.red : Color.orange).opacity(0.11))
            }

            ConversationTranscriptListView(
                store: store,
                conversationId: conversation.id,
                isRunning: liveConversation.runState == .running,
                provider: conversation.effectiveProvider,
                onBranch: { answer in
                    guard !openingThread, !isSending else { return }
                    if liveConversation.codexDesktop == true, answer.forkTurnId != nil {
                        branchAnswer = answer
                    } else {
                        excerptAnswer = answer
                    }
                },
                onEdit: editPrompt,
                scrollToBottomTrigger: scrollToBottomTrigger
            ) { quotedText in
                let prefix = quotedText
                    .split(separator: "\n")
                    .prefix(3)
                    .map { "> \($0)" }
                    .joined(separator: "\n")
                let existing = currentDraft.text
                let updated = existing.isEmpty ? "\(prefix)\n\n" : "\(existing)\n\(prefix)\n"
                draftStore.setText(updated, hostId: hostId, conversationId: conversation.id)
            }

            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
            .confirmationDialog("替换输入框里的草稿？", isPresented: Binding(
                get: { pendingPrompt != nil }, set: { if !$0 { pendingPrompt = nil } }
            ), titleVisibility: .visible, presenting: pendingPrompt) { text in
                Button("替换草稿") {
                    draftTextBinding.wrappedValue = text
                    composerFocused = true
                }
                Button("取消", role: .cancel) {}
            }

            // 输入区始终显示发送状态，不让不可用按钮静默失效。
            VStack(spacing: 6) {
                resumeActions
                    .task(id: store.stoppedByUser.contains(conversation.id)) {
                        let id = conversation.id
                        while !Task.isCancelled, store.stoppedByUser.contains(id),
                              store.transcriptsByConversation[id]?.contains(where: { $0.role == .user }) == false,
                              let cursor = store.olderCursor[id] {
                            await store.loadOlderTranscript(conversationId: id)
                            if store.olderCursor[id] == cursor { break }
                        }
                    }
                Label(sendStatusText, systemImage: sendUnavailableReason == nil ? "info.circle" : "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(sendUnavailableReason == nil ? Color.secondary : Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)

                if showInlineQuota {
                    InChatQuotaPanel(
                        provider: conversation.effectiveProvider,
                        usage: store.quotaUsage,
                        isLoading: store.isLoadingQuota,
                        onRefresh: {
                            Task { await store.refreshQuota(force: true) }
                        },
                        onOpenDetail: {
                            showQuotaSheet = true
                        },
                        onClose: {
                            withAnimation(.snappy(duration: 0.2)) {
                                showInlineQuota = false
                            }
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                if currentDraft.text.isEmpty && pendingImages.isEmpty {
                    let quotaAccent: Color = conversation.effectiveProvider == .codex ? .mint : .indigo
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ConversationShortcut(title: "截取本屏", icon: "iphone") {
                                guard let image = PendingDraftImage.captureAppWindow() else {
                                    actionError = "无法截取当前画面，请用系统截屏，再从输入框左侧的图片菜单选择「插入手机截图」"
                                    return
                                }
                                actionError = nil
                                draftStore.appendImages([image], hostId: hostId, conversationId: conversation.id, maxCount: 4)
                            }
                            .accessibilityHint("截取当前手机应用画面并加入草稿")
                            .disabled(isSending)

                            ConversationShortcut(title: "电脑截屏", icon: "desktopcomputer") {
                                draftStore.setText("请截取当前连接电脑的屏幕画面，并用 Markdown 图片语法输出截图，图片地址使用该电脑上截图文件的完整绝对路径。",
                                                   hostId: hostId, conversationId: conversation.id)
                            }

                            Button {
                                let willShow = !showInlineQuota
                                withAnimation(.snappy(duration: 0.2)) {
                                    showInlineQuota = willShow
                                }
                                if willShow {
                                    Task { await store.refreshQuota() }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "gauge.with.dots.needle.67percent")
                                        .font(.system(size: 10, weight: showInlineQuota ? .semibold : .regular))
                                    Text("额度查询")
                                        .font(.caption2.weight(showInlineQuota ? .semibold : .medium))
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(
                                    showInlineQuota
                                        ? quotaAccent.opacity(0.16)
                                        : Color(.secondarySystemGroupedBackground),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        showInlineQuota ? quotaAccent.opacity(0.45) : Color.primary.opacity(0.08),
                                        lineWidth: showInlineQuota ? 0.9 : 0.6
                                    )
                                )
                                .foregroundStyle(showInlineQuota ? quotaAccent : .primary)
                            }
                            .buttonStyle(.plain)

                            if let project = conversation.projectPath, !project.isEmpty {
                                Button {
                                    showProjectFiles = true
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "folder")
                                            .font(.system(size: 10))
                                        Text(ConversationSummary.folderLabel(project))
                                            .font(.caption2.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                    .overlay(
                                        Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.6)
                                    )
                                    .foregroundStyle(.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, showInlineQuota ? 2 : 7)
                    }
                }

                HStack(spacing: 5) {
                    let modelPillTint: Color = switch conversation.effectiveProvider {
                    case .deepseek: .cyan
                    case .claude: .orange
                    default: .indigo
                    }
                    CompactPopoverButton(arrowEdge: .bottom, width: 192) { dismiss, _ in
                        if modelOptions.isEmpty || activeModelSelection == nil {
                            CompactMenuRow("重新获取模型", systemImage: "arrow.clockwise", tint: modelPillTint) {
                                dismiss()
                                Task { await store.refreshModelsAndWorkspaces(force: true) }
                            }
                        }
                        ForEach(modelFamilies) { family in
                            let exhausted = isModelFamilyExhausted(
                                familyName: family.name,
                                provider: conversation.effectiveProvider,
                                usage: store.quotaUsage
                            )
                            let isSelected = activeModelSelection?.family.name == family.name
                            CompactMenuRow(
                                family.name,
                                badge: exhausted ? "已用完" : nil,
                                badgeTint: .orange,
                                isSelected: isSelected,
                                tint: modelPillTint
                            ) {
                                let picked = family.preferredOption(matchingEffort: activeModelSelection?.variant.effort)
                                applyModelSelection(picked.id)
                                dismiss()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: conversation.effectiveProvider == .deepseek ? "cpu.fill" : "cpu")
                                .font(.caption2)
                            Text(selectedFamilyLabel)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(modelPillTint.opacity(0.13), in: Capsule())
                        .foregroundStyle(modelPillTint)
                    }

                    if let active = activeModelSelection, active.family.hasMultipleEfforts {
                        CompactPopoverButton(arrowEdge: .bottom, width: 136) { dismiss, _ in
                            if conversation.codexDesktop == true {
                                CompactMenuSectionHeader("Fast 由电脑端控制")
                            }
                            ForEach(active.family.variants) { variant in
                                let isFast = variant.effort.contains("Fast")
                                CompactMenuRow(
                                    variant.effort.isEmpty ? variant.option.label : variant.effort,
                                    badge: isFast ? "高用量" : nil,
                                    badgeTint: .purple,
                                    isSelected: selectedModel == variant.option.id,
                                    tint: .purple
                                ) {
                                    applyModelSelection(variant.option.id)
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 9))
                                Text(active.variant.effort)
                                    .font(.caption2.weight(.semibold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 8))
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4)
                            .background(Color.purple.opacity(0.13), in: Capsule())
                            .foregroundStyle(.purple)
                        }
                    }

                    Button {
                        showSkillPicker = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 9.5))
                            Text(conversation.effectiveProvider == .codex ? "$ Skill" : "/ Skill")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7.5)
                        .padding(.vertical, 4)
                        .background(Color.purple.opacity(0.11), in: Capsule())
                        .overlay(Capsule().stroke(Color.purple.opacity(0.28), lineWidth: 0.6))
                        .foregroundStyle(.purple)
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)

                    permissionCapsule

                    Text(store.connectionChannelLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.top, currentDraft.text.isEmpty && pendingImages.isEmpty ? 2 : 8)

                if hasPendingPhotos {
                    ProgressView("正在载入图片…")
                        .controlSize(.small)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                }

                if !pendingImages.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(pendingImages) { img in
                                ZStack(alignment: .topTrailing) {
                                    Button {
                                        if let full = img.fullImage() {
                                            previewingPendingImage = PendingImagePreviewTarget(id: img.id, image: full)
                                        }
                                    } label: {
                                        Image(uiImage: img.thumbnail)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 64, height: 64)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10)
                                                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                                            )
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        draftStore.removeImage(id: img.id, hostId: hostId, conversationId: conversation.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 17))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.75))
                                    }
                                    .buttonStyle(.plain)
                                    .offset(x: 5, y: -5)
                                }
                                .padding(.top, 5)
                            }
                        }
                        .padding(.horizontal, 12)
                    }
                }

                HStack(alignment: .bottom, spacing: 8) {
                    CompactPopoverButton(
                        arrowEdge: .bottom,
                        width: 156,
                        disabled: isSending || hasPendingPhotos || pendingImages.count >= 4
                    ) { _, dismissThen in
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            CompactMenuRow("拍照上传", systemImage: "camera") {
                                dismissThen { showCameraPicker = true }
                            }
                        }
                        CompactMenuRow("插入手机截图", systemImage: "iphone") {
                            dismissThen {
                                screenshotsOnly = true
                                showPhotoPicker = true
                            }
                        }
                        CompactMenuRow("从相册选择", systemImage: "photo.on.rectangle") {
                            dismissThen {
                                screenshotsOnly = false
                                showPhotoPicker = true
                            }
                        }
                    } label: {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 19))
                            .foregroundStyle(.indigo)
                            .frame(width: 36, height: 36)
                            .background(Color.indigo.opacity(0.1), in: Circle())
                    }
                    .photosPicker(
                        isPresented: $showPhotoPicker,
                        selection: $photoPickerItems,
                        maxSelectionCount: max(1, 4 - pendingImages.count),
                        matching: screenshotsOnly ? .screenshots : .images
                    )
                    .onChange(of: photoPickerItems) { _, newItems in
                        guard !newItems.isEmpty else { return }
                        let targetHost = hostId
                        let targetConv = conversation.id
                        photoPickerItems = []
                        guard !isSending else { return }
                        photoLoader.load(newItems) { loaded, hadFailures in
                            guard targetHost == hostId, !isSending else { return }
                            if hadFailures {
                                actionError = "部分图片加载失败，请重新选择"
                            }
                            draftStore.appendImages(loaded, hostId: targetHost, conversationId: targetConv, maxCount: 4)
                        }
                    }

                    let inputPlaceholder: String = {
                        if delivery == .append { return "运行中，输入内容可追加消息…" }
                        if delivery == .steer { return "运行中，输入内容可立即引导…" }
                        switch conversation.effectiveProvider {
                        case .codex: return "向 Codex 发送追问…"
                        case .claude: return "向 Claude Code 发送追问…"
                        case .deepseek: return "向 DeepSeek 发送追问…"
                        case .antigravity: return "向 Antigravity 发送追问…"
                        }
                    }()
                    TextField(
                        inputPlaceholder,
                        text: draftTextBinding,
                        axis: .vertical
                    )
                    .font(.subheadline)
                    .focused($composerFocused)
                    .lineLimit(1...5)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.card, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18)
                            .stroke(palette.border, lineWidth: 0.85)
                    )

                    let isActiveTask = liveConversation.runState == .running
                        || liveConversation.runState == .waitingApproval
                        || liveConversation.runState == .cancelling
                    let showStopButton = isActiveTask
                        && !currentDraft.hasContent
                        && (liveConversation.canStopTask || liveConversation.runState == .cancelling)
                    let cooperativeStop = liveConversation.effectiveProvider == .antigravity
                        && liveConversation.agyStopMode == "request"
                    let canSend = !openingThread
                        && !hasPendingPhotos
                        && store.canAttemptSend
                        && currentDraft.hasContent
                        && (liveConversation.runState == .idle || delivery != nil)

                    Group {
                        if showStopButton {
                            Button {
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                stopTurn = liveConversation.desktopTurn
                                if cooperativeStop || stopTurn != nil {
                                    confirmStop = true
                                } else {
                                    triggerStop()
                                }
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(palette.isDark ? Color.white.opacity(0.11) : Color.red.opacity(0.12))
                                        .overlay(
                                            Circle()
                                                .stroke(Color.red.opacity(palette.isDark ? 0.35 : 0.28), lineWidth: 1)
                                        )
                                    if isCancelling || liveConversation.runState == .cancelling {
                                        ProgressView()
                                            .controlSize(.mini)
                                            .tint(.red)
                                    } else {
                                        RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                            .fill(Color(red: 0.94, green: 0.29, blue: 0.27))
                                            .frame(width: 13, height: 13)
                                    }
                                }
                                .frame(width: 34, height: 34)
                            }
                            .buttonStyle(.plain)
                            .disabled(isCancelling || liveConversation.runState == .cancelling)
                            .accessibilityLabel(cooperativeStop ? "请求停止当前任务" : "停止当前任务")
                            .confirmationDialog(
                                cooperativeStop ? "请求 Antigravity 停止？" : "中断 Codex 桌面当前任务？",
                                isPresented: $confirmStop,
                                titleVisibility: .visible
                            ) {
                                Button("发送停止请求", role: .destructive) { triggerStop() }
                                Button("取消", role: .cancel) {}
                            } message: {
                                Text(cooperativeStop
                                     ? "将向当前会话发送停止指令并拒绝待执行的工具。已经开始的操作可能继续，最长等待确认 60 秒。"
                                     : "已执行的操作不会撤销。")
                            }
                        } else {
                            Button {
                                if delivery == .restart { confirmRestart = true }
                                else { sendDraft(mode: delivery) }
                            } label: {
                                if isSending {
                                    ProgressView()
                                        .frame(width: 34, height: 34)
                                } else {
                                    ZStack {
                                        Circle()
                                            .fill(canSend ? palette.accent : Color.secondary.opacity(0.28))
                                        Image(systemName: delivery == .append ? "arrow.right" : "arrow.up")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                    .frame(width: 34, height: 34)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isSending || !canSend)
                            .accessibilityLabel(delivery == .append ? "追加消息" : (delivery == .steer ? "立即引导发送" : "发送消息"))
                            .confirmationDialog("停止当前任务并发送新消息？", isPresented: $confirmRestart, titleVisibility: .visible) {
                                Button("停止后继续", role: .destructive) {
                                    guard delivery == .restart else { return }
                                    sendDraft(mode: .restart)
                                }
                                Button("取消", role: .cancel) {}
                            }
                        }
                    }
                    .animation(.snappy(duration: 0.18), value: showStopButton)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
            .background(palette.isDark ? AnyShapeStyle(palette.elevated.opacity(0.96)) : AnyShapeStyle(.ultraThinMaterial))
            .overlay(alignment: .top) { Divider().overlay(palette.hairline) }
        }
        .background(
            ChatBackgroundView(
                palette: palette,
                config: bgStore.config,
                customImage: bgStore.customImage
            )
        )
        .navigationTitle(liveConversation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if liveConversation.codexDesktop == true {
                ToolbarItem(placement: .topBarTrailing) {
                    CompactPopoverButton(
                        arrowEdge: .top,
                        width: 152,
                        disabled: openingThread || isSending
                    ) { dismiss, dismissThen in
                        CompactMenuRow("连接原会话", systemImage: "link") {
                            dismiss()
                            openDesktopSession(fork: false)
                        }
                        CompactMenuRow("分支续聊", systemImage: "arrow.triangle.branch") {
                            dismissThen { confirmBranch = true }
                        }
                    } label: {
                        Image(systemName: openingThread ? "hourglass" : "arrow.triangle.branch")
                    }
                    .accessibilityLabel("接管与分支续聊")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showBubbleGallery = true
                } label: {
                    Image(systemName: "paintpalette")
                        .symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel("聊天气泡装扮")
            }
            ToolbarItem(placement: .topBarTrailing) {
                CompactPopoverButton(arrowEdge: .top, width: 170) { _, dismissThen in
                    CompactMenuRow("查看项目文件", systemImage: "doc.text.magnifyingglass") {
                        dismissThen {
                            projectFilesTab = .files
                            showProjectFiles = true
                        }
                    }
                    CompactMenuRow("查看 Git 提交记录", systemImage: "clock.arrow.circlepath") {
                        dismissThen {
                            projectFilesTab = .git
                            showProjectFiles = true
                        }
                    }
                    CompactMenuDivider()
                    CompactMenuRow("重命名会话…", systemImage: "pencil") {
                        dismissThen {
                            renameDraft = liveConversation.title
                            showRenameAlert = true
                        }
                    }
                    CompactMenuRow("主题与对话背景", systemImage: "sparkles.rectangle.stack") {
                        dismissThen { showThemeGallery = true }
                    }
                    CompactMenuRow("聊天气泡装扮", systemImage: "paintpalette") {
                        dismissThen { showBubbleGallery = true }
                    }
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                        .symbolRenderingMode(.hierarchical)
                }
                .accessibilityLabel("项目文件与 Git 记录")
            }
        }
        .navigationDestination(item: $branch) { target in
            AnyView(ConversationDetailView(store: store, draftStore: draftStore, conversation: target))
        }
        .alert("已连接原会话", isPresented: $resumed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("未发送消息，未中断任务。")
        }
        .alert("从这轮回答新建分支？", isPresented: Binding(
            get: { branchAnswer != nil }, set: { if !$0 { branchAnswer = nil } }
        ), presenting: branchAnswer) { answer in
            Button("新建分支") {
                if let turn = answer.forkTurnId { openDesktopSession(fork: true, turnId: turn) }
            }
            Button("取消", role: .cancel) {}
        } message: { answer in
            Text("保留这轮完整回答和之前的上下文，不包含后续对话。原会话和草稿不变，工作目录中的文件不会回退。\n\n" + String(answer.text.prefix(90)))
        }
        .alert("创建分支继续聊？", isPresented: $confirmBranch) {
            Button("分支续聊") { openDesktopSession(fork: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("复制已保存的上下文和当前草稿，不自动发送。原任务会继续运行，两个会话可能修改同一目录。")
        }
        .sheet(isPresented: $showProjectFiles) {
            ProjectFilesSheet(store: store, initialPath: liveConversation.projectPath, initialTab: projectFilesTab)
        }
        .alert("重命名会话", isPresented: $showRenameAlert) {
            TextField("输入新标题", text: $renameDraft)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let targetTitle = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !targetTitle.isEmpty else { return }
                Task {
                    let ok = await store.renameConversation(id: conversation.id, title: targetTitle)
                    if !ok { actionError = store.lastError ?? "重命名失败，请检查电脑连接状态" }
                }
            }
            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("将同步更新电脑桌面端的会话名称。")
        }
        .sheet(isPresented: $showThemeGallery) {
            ThemeGallerySheet(bgStore: bgStore)
        }
        .sheet(isPresented: $showBubbleGallery) {
            ChatBubbleGallerySheet()
        }
        .sheet(item: $excerptAnswer) { answer in
            ExcerptNewConversationSheet(
                store: store,
                sourceConversation: liveConversation,
                targetAnswer: answer,
                transcriptItems: store.transcriptsByConversation[conversation.id] ?? [],
                selectedModel: activeModelSelection?.variant.option.id
            ) { created in
                excerptAnswer = nil
                branch = created
            }
        }
        .sheet(isPresented: $showSkillPicker) {
            SkillPickerSheet(store: store, provider: conversation.effectiveProvider) { skill in
                let text = skill.inserting(into: currentDraft.text, replacing: insertedSkill)
                draftStore.setText(text, hostId: hostId, conversationId: conversation.id)
                insertedSkill = skill
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $showCameraPicker) {
            CameraImagePicker { captured in
                showCameraPicker = false
                guard let captured,
                      let jpeg = captured.jpegData(compressionQuality: 0.9),
                      let compressed = PendingDraftImage.compress(jpeg) else { return }
                draftStore.appendImages([compressed], hostId: hostId, conversationId: conversation.id, maxCount: 4)
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $previewingPendingImage) { target in
            LocalFullScreenImageViewer(
                image: target.image,
                onDelete: {
                    draftStore.removeImage(id: target.id, hostId: hostId, conversationId: conversation.id)
                },
                onDismiss: {
                    previewingPendingImage = nil
                }
            )
        }
        .sheet(isPresented: $showQuotaSheet) {
            QuotaDetailSheet(
                usage: store.quotaUsage,
                isLoading: store.isLoadingQuota,
                agents: store.agents,
                initialTab: QuotaProviderTab(rawValue: conversation.effectiveProvider.rawValue) ?? .antigravity,
                onRefresh: {
                    Task { await store.refreshQuota(force: true) }
                }
            )
            .presentationDetents([.medium, .large])
        }
        .task(id: conversation.id) {
            let saved = ModelPreferenceStore.model(forConversation: conversation.id)
            selectedModel = saved.isEmpty
                ? ModelPreferenceStore.lastModel(forProvider: conversation.effectiveProvider)
                : saved
            if conversation.effectiveProvider == .codex && conversation.codexDesktop != false && selectedModel.hasSuffix(":fast") {
                selectedModel.removeLast(5)
            }
            if store.quotaUsage == nil {
                Task { await store.refreshQuota() }
            }
            if store.availableModels.antigravity.isEmpty {
                await store.refreshModelsAndWorkspaces()
            }
            guard !Task.isCancelled else { return }
            await store.subscribeTranscript(conversationId: conversation.id)
            guard !Task.isCancelled else { return }
            await store.loadTranscript(conversationId: conversation.id)
            guard !Task.isCancelled else { return }
            scrollToBottomTrigger += 1
        }
        .onChange(of: draftStore.key(hostId: hostId, conversationId: conversation.id)) { _, _ in
            resetPhotoLoading()
        }
        .onDisappear {
            resetPhotoLoading()
            Task {
                await store.unsubscribeTranscript(conversationId: conversation.id)
            }
        }
    }
}

private struct ConversationRunningBanner: View {
    @Bindable var store: ApprovalStore
    let conversation: ConversationSummary
    @Binding var actionError: String?

    private var live: ConversationSummary {
        store.conversations.first(where: { $0.id == conversation.id }) ?? conversation
    }

    var body: some View {
        if live.runState == .running || live.runState == .cancelling || live.canStopTask {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(bannerText)
                    .font(.caption.bold())
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(bannerTint.opacity(0.14))
        }
    }

    private var bannerTint: Color {
        switch live.effectiveProvider {
        case .codex: .mint
        case .claude: .orange
        case .deepseek: .cyan
        case .antigravity: .indigo
        }
    }

    private var bannerText: String {
        if live.runState == .cancelling {
            return live.agyStopMode == "request" ? "等待桌面端确认停止…" : "正在停止任务…"
        }
        if live.runState == .waitingApproval { return "Antigravity 正在等待审批…" }
        switch live.effectiveProvider {
        case .codex: return "Codex 正在电脑上执行…"
        case .deepseek: return "DeepSeek 正在电脑上执行…"
        case .claude: return "Claude Code 正在电脑上执行…"
        case .antigravity: return "Antigravity 正在思考与执行…"
        }
    }
}

private struct ConversationApprovalBanner: View {
    @Bindable var store: ApprovalStore
    let conversationId: String

    var body: some View {
        if let topApproval = store.pendingApprovals.first(where: { $0.conversationId == conversationId }) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("待审批：\(topApproval.toolName)")
                        .font(.caption.bold())
                    Text(topApproval.redactedPreview)
                        .font(.caption2.monospaced())
                        .lineLimit(1)
                }
                Spacer()
                let isBusy = store.inFlightApprovalIds.contains(topApproval.id)
                Button("允许") {
                    Task {
                        _ = await store.decide(approvalId: topApproval.id, decision: .allow, reason: "Approved in conversation view")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.small)
                .disabled(isBusy)

                Button("拒绝", role: .destructive) {
                    Task {
                        _ = await store.decide(approvalId: topApproval.id, decision: .deny, reason: "Denied in conversation view")
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
                .disabled(isBusy)
            }
            .padding(10)
            .background(.orange.opacity(0.14))
        }
    }
}

// MARK: - Grouped Transcript List (Tool Call Aggregation)

private struct ConversationTranscriptListView: View {
    @Bindable var store: ApprovalStore
    let conversationId: String
    let isRunning: Bool
    let provider: AgentProvider
    let onBranch: (TranscriptItem) -> Void
    let onEdit: (String) -> Void
    let scrollToBottomTrigger: Int
    let onQuote: (String) -> Void

    @State private var loadingPage = false
    @State private var isAtBottom = true
    @State private var unreadCount = 0

    private let bottomAnchorId = "__bottom_anchor__"

    private var allItems: [TranscriptItem] {
        store.transcriptsByConversation[conversationId] ?? []
    }

    private var groupedEntries: [TranscriptDisplayEntry] {
        let desktop = store.conversations.first(where: { $0.id == conversationId })?.codexDesktop == true
        return groupTranscriptItems(allItems[...], desktop: desktop)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if store.olderCursor[conversationId] != nil {
                            HStack {
                                Spacer()
                                Button {
                                    let anchor = groupedEntries.first?.id
                                    loadingPage = true
                                    Task {
                                        await store.loadOlderTranscript(conversationId: conversationId)
                                        await Task.yield()
                                        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                                        loadingPage = false
                                    }
                                } label: {
                                    Label(loadingPage ? "正在加载…" : "加载更早消息", systemImage: "arrow.up.circle")
                                        .font(.caption.weight(.medium))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                                        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                                }
                                .buttonStyle(.plain)
                                .disabled(loadingPage)
                                Button("回到开头") {
                                    loadingPage = true
                                    Task {
                                        while !Task.isCancelled, let cursor = store.olderCursor[conversationId] {
                                            await store.loadOlderTranscript(conversationId: conversationId)
                                            if store.olderCursor[conversationId] == cursor { break }
                                        }
                                        await Task.yield()
                                        if let first = groupedEntries.first { proxy.scrollTo(first.id, anchor: .top) }
                                        loadingPage = false
                                    }
                                }
                                .disabled(loadingPage)
                                .font(.caption.weight(.medium))
                                Spacer()
                            }
                            .padding(.bottom, 4)
                        }

                        ForEach(groupedEntries) { entry in
                            switch entry {
                            case let .answer(final, process):
                                CompletedAnswerView(final: final, process: process, store: store,
                                                    onQuote: onQuote, onEdit: onEdit, onBranch: onBranch)
                                    .id(entry.id)
                            case let .single(item):
                                TranscriptItemRow(item: item, store: store, onQuote: onQuote, onEdit: onEdit, onBranch: onBranch)
                                    .equatable()
                                    .id(entry.id)
                            case let .toolGroup(_, items):
                                ToolActivityGroupRow(items: items)
                                    .id(entry.id)
                            }
                        }

                        if isRunning {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.mini)
                                let runningHint: String = switch provider {
                                case .codex: "Codex 正在执行中…"
                                case .claude: "Claude Code 正在执行中…"
                                case .deepseek: "DeepSeek 正在执行中…"
                                case .antigravity: "Antigravity 正在思考中…"
                                }
                                Text(runningHint)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        }

                        Color.clear
                            .frame(height: 1)
                            .id(bottomAnchorId)
                            .onAppear {
                                isAtBottom = true
                                unreadCount = 0
                            }
                            .onDisappear {
                                isAtBottom = false
                            }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .refreshable {
                    await store.loadTranscript(conversationId: conversationId)
                }
                .onChange(of: scrollToBottomTrigger) { _, _ in
                    proxy.scrollTo(bottomAnchorId, anchor: .bottom)
                    unreadCount = 0
                }
                .onChange(of: allItems.last?.id) { oldID, newID in
                    guard newID != nil else { return }
                    let newCount = allItems.count
                    let oldCount = oldID.flatMap { old in allItems.lastIndex(where: { $0.id == old }).map { $0 + 1 } } ?? 0
                    guard newCount > oldCount else { return }
                    if isAtBottom || oldCount == 0 {
                        proxy.scrollTo(bottomAnchorId, anchor: .bottom)
                        unreadCount = 0
                    } else {
                        unreadCount += (newCount - oldCount)
                    }
                }

                if !isAtBottom && !allItems.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.25)) {
                            proxy.scrollTo(bottomAnchorId, anchor: .bottom)
                        }
                        unreadCount = 0
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down")
                                .font(.caption.bold())
                            Text(unreadCount > 0 ? "\(unreadCount) 条新消息" : "回到底部")
                                .font(.caption.bold())
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.indigo.opacity(0.35), lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                    }
                    .padding(.trailing, 14)
                    .padding(.bottom, 12)
                }
            }
        }
    }
}

private struct CompletedAnswerView: View {
    let final: TranscriptItem
    let process: [TranscriptItem]
    let store: ApprovalStore
    let onQuote: (String) -> Void
    let onEdit: (String) -> Void
    let onBranch: (TranscriptItem) -> Void
    @State private var expanded = false
    @GestureState private var drag: CGSize = .zero
    private var distance: CGFloat { max(0, drag.width) }
    private let threshold: CGFloat = 72

    private func message(_ item: TranscriptItem) -> some View {
        TranscriptItemRow(item: item, store: store, onQuote: onQuote, onEdit: onEdit,
                          onBranch: onBranch, branchTarget: final)
    }

    private func leftSwipeDistance(_ value: DragGesture.Value) -> CGFloat {
        let delta = value.translation
        guard -delta.width > abs(delta.height) * 1.8 else { return 0 }
        return min(-delta.width, 92)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .updating($drag) { value, state, _ in
                guard state.width >= 0 else { return }
                let dx = leftSwipeDistance(value)
                if state == .zero && dx == 0 { state.width = -1; return }
                state = CGSize(width: dx, height: value.startLocation.y)
            }
            .onEnded { value in
                if drag.width >= 0 && leftSwipeDistance(value) >= threshold { onBranch(final) }
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !process.isEmpty {
                let tools = process.filter { $0.role == .tool }.count
                Button {
                    withAnimation(.snappy(duration: 0.2)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.right").rotationEffect(.degrees(expanded ? 90 : 0))
                        Text("执行过程")
                        if tools > 0 { Text("· \(tools) 次工具调用") }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 32)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("从这里新建分支", systemImage: "arrow.triangle.branch") { onBranch(final) }
                }
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(process) { item in
                            if item.role == .tool {
                                Label(item.text, systemImage: "wrench.and.screwdriver")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            } else { message(item) }
                        }
                    }
                    .padding(.leading, 12)
                    .overlay(alignment: .leading) { Rectangle().fill(.indigo.opacity(0.25)).frame(width: 2) }
                }
            }
            message(final)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .offset(x: -distance)
        .background(alignment: .topTrailing) {
            if distance > 0 {
                VStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch").font(.title3)
                    Text("新建分支").font(.caption2.bold())
                }
                .foregroundStyle(distance >= threshold ? Color.indigo : Color.secondary)
                .frame(width: threshold)
                .opacity(min(1, distance / threshold))
                .offset(y: max(0, drag.height - 22))
            }
        }
        .simultaneousGesture(swipe)
        .sensoryFeedback(.impact(weight: .light), trigger: distance >= threshold) { _, reached in reached }
        .accessibilityAction(named: "从这里新建分支") { onBranch(final) }
    }
}

private struct ToolActivityGroupRow: View {
    let items: [TranscriptItem]
    @State private var isExpanded = false

    private var summaryText: String {
        let lastText = items.last?.text ?? ""
        if lastText.isEmpty {
            return "\(items.count) 条工具记录"
        }
        return "\(items.count) 条工具记录 · \(lastText)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 10))
                        .foregroundStyle(.indigo)
                    Text(summaryText)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { item in
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 10))
                                .foregroundStyle(.indigo.opacity(0.8))
                            Text(item.text)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(.trailing, 24)
    }
}

// 仅在用户选择文本时创建原生视图，避免为聊天列表中的每一段文字创建 UITextView。
private struct MessageSelection: Identifiable {
    let id = UUID()
    let text: String
}

private struct SelectableMessageText: UIViewRepresentable {
    let text: String
    @Binding var selection: String

    final class Coordinator: NSObject, UITextViewDelegate {
        let selection: Binding<String>

        init(_ selection: Binding<String>) {
            self.selection = selection
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let range = textView.selectedTextRange, !range.isEmpty else {
                selection.wrappedValue = ""
                return
            }
            selection.wrappedValue = textView.text(in: range) ?? ""
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 15, bottom: 20, right: 15)
        view.text = text
        view.delegate = context.coordinator
        return view
    }

    // 选区变化时不能重新设置 text，否则会重置系统选区和滚动位置。
    func updateUIView(_ view: UITextView, context: Context) {}
}

private struct MessageSelectionSheet: View {
    let text: String
    let onQuote: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("长按或双击文字，拖动两端选择范围")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                Divider()
                SelectableMessageText(text: text, selection: $selection)
                Divider()
                HStack(spacing: 12) {
                    Button {
                        onQuote(selection)
                        dismiss()
                    } label: {
                        Label("引用选中内容", systemImage: "quote.bubble")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        UIPasteboard.general.string = selection
                        dismiss()
                    } label: {
                        Label("复制选中内容", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .font(.subheadline)
                .disabled(selection.isEmpty)
                .padding()
            }
            .navigationTitle("选择文本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct TranscriptItemRow: View, @MainActor Equatable {
    let item: TranscriptItem
    let store: ApprovalStore
    let onQuote: (String) -> Void
    let onEdit: (String) -> Void
    let onBranch: (TranscriptItem) -> Void
    var branchTarget: TranscriptItem? = nil
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.userBubbleStyle) private var userBubbleStyle
    @Environment(\.assistantBubbleStyle) private var assistantBubbleStyle
    @State private var isExpanded = false

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    static func == (lhs: TranscriptItemRow, rhs: TranscriptItemRow) -> Bool {
        lhs.item == rhs.item && lhs.branchTarget == rhs.branchTarget
    }

    @State private var exporting = false
    @State private var selectionTarget: MessageSelection?
    @GestureState private var excerptDrag: CGSize = .zero

    private var canExcerptBranch: Bool {
        item.role == .assistant && item.kind == .text && branchTarget == nil
    }

    private var excerptDistance: CGFloat { max(0, excerptDrag.width) }
    private let excerptThreshold: CGFloat = 72

    private func excerptSwipeDistance(_ value: DragGesture.Value) -> CGFloat {
        let delta = value.translation
        guard -delta.width > abs(delta.height) * 1.8 else { return 0 }
        return min(-delta.width, 92)
    }

    private var excerptSwipe: some Gesture {
        DragGesture(minimumDistance: 18, coordinateSpace: .local)
            .updating($excerptDrag) { value, state, _ in
                guard canExcerptBranch, state.width >= 0 else { return }
                let dx = excerptSwipeDistance(value)
                if state == .zero && dx == 0 { state.width = -1; return }
                state = CGSize(width: dx, height: value.startLocation.y)
            }
            .onEnded { value in
                guard canExcerptBranch else { return }
                if excerptDrag.width >= 0 && excerptSwipeDistance(value) >= excerptThreshold {
                    onBranch(item)
                }
            }
    }

    var body: some View {
        rowContent
            .offset(x: canExcerptBranch ? -excerptDistance : 0)
            .background(alignment: .topTrailing) {
                if canExcerptBranch && excerptDistance > 0 {
                    VStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.branch").font(.title3)
                        Text("摘录新聊").font(.caption2.bold())
                    }
                    .foregroundStyle(excerptDistance >= excerptThreshold ? Color.indigo : Color.secondary)
                    .frame(width: excerptThreshold)
                    .opacity(min(1, excerptDistance / excerptThreshold))
                    .offset(y: max(0, excerptDrag.height - 22))
                }
            }
            .simultaneousGesture(excerptSwipe)
            .sensoryFeedback(.impact(weight: .light), trigger: excerptDistance >= excerptThreshold) { _, reached in reached }
            .sheet(isPresented: $exporting) {
                MessageImageExport(item: item, store: store)
            }
            .sheet(item: $selectionTarget) { target in
                MessageSelectionSheet(text: target.text, onQuote: onQuote)
            }
    }

    @ViewBuilder
    private var rowContent: some View {
        switch item.kind {
        case .toolCall, .toolResult, .status:
            if item.role == .system && item.toolName == "model_switch" {
                HStack {
                    Spacer()
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10))
                            .foregroundStyle(.indigo)
                        Text(item.text)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(Color(.secondarySystemGroupedBackground).opacity(0.9), in: Capsule())
                    .overlay(Capsule().stroke(Color.indigo.opacity(0.18), lineWidth: 0.6))
                    Spacer()
                }
                .padding(.vertical, 2)
            } else {
                HStack(spacing: 5) {
                    Image(systemName: activityIcon)
                        .font(.system(size: 10))
                        .foregroundStyle(activityTint)
                    Text(item.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color(.secondarySystemGroupedBackground).opacity(0.8), in: RoundedRectangle(cornerRadius: 9))
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(Color.primary.opacity(0.05), lineWidth: 0.5)
                )
                .padding(.trailing, 28)
            }

        case .error:
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("执行异常", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(.red)
                    Text(item.text)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                    Text(item.timestamp, style: .time)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.red.opacity(0.25), lineWidth: 0.75)
                )
                .contextMenu {
                    selectTextButton(item.text)
                    Button {
                        UIPasteboard.general.string = item.text
                    } label: {
                        Label("复制错误信息", systemImage: "doc.on.doc")
                    }
                }
                Spacer(minLength: 32)
            }

        case .text:
            let hasImages = !(item.images?.isEmpty ?? true)
            let preview = messagePreview(item.text)
            let isLongMessage = preview.endIndex != item.text.endIndex
            let displayText = isLongMessage && !isExpanded ? String(preview) + "\n…" : item.text
            let trimmedDisplay = displayText.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasVisibleText = !trimmedDisplay.isEmpty && !(hasImages && trimmedDisplay == "[图片]")
            if item.role == .user {
                HStack {
                    Spacer(minLength: 42)
                    VStack(alignment: .trailing, spacing: 6) {
                        if let images = item.images, !images.isEmpty {
                            AuthenticatedImageGrid(images: images, store: store, alignment: .trailing)
                                .contextMenu { messageContextMenu }
                        }
                        if hasVisibleText {
                            StyledChatBubble(style: userBubbleStyle, role: .user, palette: palette) { appearance in
                                VStack(alignment: .trailing, spacing: 5) {
                                    MarkdownMessageView(text: displayText, isUser: true, ink: appearance.ink)
                                        .equatable()
                                    if isLongMessage {
                                        Button(isExpanded ? "收起" : "展开全文") {
                                            isExpanded.toggle()
                                        }
                                        .font(.caption2.bold())
                                        .foregroundStyle(appearance.ink.accent)
                                    }
                                    Text(item.timestamp, style: .time)
                                        .font(.system(size: 10))
                                        .foregroundStyle(appearance.ink.secondary)
                                }
                            }
                            .contextMenu {
                                messageContextMenu
                            }
                        } else {
                            Text(item.timestamp, style: .time)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .padding(.trailing, 4)
                        }
                    }
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 6) {
                        if let images = item.images, !images.isEmpty {
                            AuthenticatedImageGrid(images: images, store: store, alignment: .leading)
                                .contextMenu { messageContextMenu }
                        }
                        if hasVisibleText {
                            StyledChatBubble(style: assistantBubbleStyle, role: .assistant, palette: palette) { appearance in
                                VStack(alignment: .leading, spacing: 5) {
                                    MarkdownMessageView(text: displayText, isUser: false, ink: appearance.ink)
                                        .equatable()
                                    if isLongMessage {
                                        Button(isExpanded ? "收起" : "展开全文") {
                                            isExpanded.toggle()
                                        }
                                        .font(.caption2.bold())
                                        .foregroundStyle(appearance.ink.accent)
                                    }
                                    Text(item.timestamp, style: .time)
                                        .font(.system(size: 10))
                                        .foregroundStyle(appearance.ink.secondary)
                                }
                            }
                            .contextMenu {
                                messageContextMenu
                            }
                        } else {
                            Text(item.timestamp, style: .time)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 4)
                        }
                    }
                    Spacer(minLength: 24)
                }
            }
        }
    }

    private func selectTextButton(_ text: String) -> some View {
        Button {
            selectionTarget = MessageSelection(text: text)
        } label: {
            Label("选择文本", systemImage: "text.cursor")
        }
    }

    @ViewBuilder
    private var messageContextMenu: some View {
        if item.role == .assistant, let target = branchTarget, target.forkTurnId != nil,
           store.conversations.first(where: { $0.id == item.conversationId })?.codexDesktop == true {
            Button { onBranch(target) } label: {
                Label("从这里新建分支", systemImage: "arrow.triangle.branch")
            }
        } else if canExcerptBranch {
            Button { onBranch(item) } label: {
                Label("从这里摘录开新会话", systemImage: "arrow.triangle.branch")
            }
        }
        Button { exporting = true } label: {
            Label("导出为图片", systemImage: "photo.on.rectangle")
        }
        let cleanFull = cleanMessageForCopy(item.text)
        if !cleanFull.isEmpty {
            if item.role == .user {
                Button { onEdit(cleanFull) } label: {
                    Label("编辑后重发", systemImage: "pencil")
                }
            }
            selectTextButton(cleanFull)
            Button {
                UIPasteboard.general.string = cleanFull
            } label: {
                Label("复制全文", systemImage: "doc.on.doc")
            }
            Button {
                onQuote(cleanFull)
            } label: {
                Label("引用到输入框", systemImage: "quote.bubble")
            }
        }
    }

    private var activityIcon: String {
        let name = (item.toolName ?? "").lowercased()
        if name.contains("read") || name.contains("view") || name.contains("outline") || name.contains("slice") {
            return "doc.text.magnifyingglass"
        }
        if name.contains("edit") || name.contains("write") || name.contains("apply_edits") {
            return "pencil.line"
        }
        if name.contains("command") || name.contains("checks") {
            return "terminal"
        }
        if name.contains("search") || name.contains("grep") || name.contains("find") {
            return "magnifyingglass"
        }
        return item.kind == .toolResult ? "checkmark.circle" : "wrench"
    }

    private var activityTint: Color {
        let name = (item.toolName ?? "").lowercased()
        if name.contains("edit") || name.contains("write") || name.contains("apply_edits") {
            return .orange
        }
        if name.contains("command") || name.contains("checks") {
            return .purple
        }
        return .indigo
    }
}

struct CameraImagePicker: UIViewControllerRepresentable {
    let onPicked: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPicked: onPicked)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onPicked: (UIImage?) -> Void

        init(onPicked: @escaping (UIImage?) -> Void) {
            self.onPicked = onPicked
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = info[.originalImage] as? UIImage
            onPicked(image)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPicked(nil)
        }
    }
}

