import SwiftUI
import AntigravityRemoteShared

private enum ConversationRemovalBlocker {
    case pendingApproval
    case activeTask

    var message: String {
        switch self {
        case .pendingApproval: "请先处理该会话的待审批请求。"
        case .activeTask: "请先停止该会话中正在运行的任务。"
        }
    }
}

private extension ConversationSummary {
    var removalBlocker: ConversationRemovalBlocker? {
        if runState == .waitingApproval || pendingApprovalCount > 0 { return .pendingApproval }
        if runState == .running || runState == .cancelling { return .activeTask }
        return nil
    }
}

// MARK: - Strict Delete Confirmation Sheet

struct DeleteConversationSheet: View {
    @Bindable var store: ApprovalStore
    let conversation: ConversationSummary
    let onDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false
    @State private var isDeleting = false
    @State private var isArchiving = false
    @State private var errorMessage: String?

    private var removalBlocker: ConversationRemovalBlocker? {
        let live = store.conversations.first { $0.id == conversation.id } ?? conversation
        return live.removalBlocker
    }

    private var isBusy: Bool { removalBlocker != nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("永久删除会话")
                                .font(.headline)
                            Text("此操作会直接删除 电脑本地的会话记录与历史上下文，无法恢复。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("待删除会话信息") {
                    LabeledContent("标题") {
                        Text(conversation.title)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    LabeledContent("引擎") {
                        let engineLabel: String = switch conversation.effectiveProvider {
                        case .codex: "Codex"
                        case .claude: "Claude Code"
                        case .deepseek: "DeepSeek Harness"
                        case .antigravity: "Antigravity"
                        }
                        Text(engineLabel)
                    }
                    if let project = conversation.projectPath, !project.isEmpty {
                        LabeledContent("目录") {
                            Text(ConversationSummary.folderLabel(project))
                        }
                    }
                }

                if let removalBlocker {
                    Section {
                        Label("暂时无法删除或归档。\(removalBlocker.message)", systemImage: "hand.raised.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Section {
                        Toggle(isOn: $confirmed) {
                            Text("我已确认永久删除，此操作不可撤销")
                                .font(.subheadline.weight(.medium))
                        }
                        .tint(.red)
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "xmark.octagon.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button {
                            guard !isBusy else { return }
                            isArchiving = true
                            self.errorMessage = nil
                            Task {
                                defer { isArchiving = false }
                                guard !isBusy else { return }
                                let ok = await store.archiveConversation(id: conversation.id)
                                if ok {
                                    onDeleted()
                                    dismiss()
                                } else {
                                    self.errorMessage = store.lastError ?? "归档失败，请检查 电脑连接状态。"
                                }
                            }
                        } label: {
                            Label(isArchiving ? "归档中…" : "改为归档隐藏", systemImage: "archivebox")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.orange)
                        }
                        .disabled(isBusy || isDeleting || isArchiving)
                    }
                }
            }
            .navigationTitle("删除确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isDeleting || isArchiving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isDeleting ? "删除中…" : "确认删除", role: .destructive) {
                        guard !isBusy else { return }
                        isDeleting = true
                        errorMessage = nil
                        Task {
                            defer { isDeleting = false }
                            guard !isBusy else { return }
                            let ok = await store.deleteConversation(id: conversation.id)
                            if ok {
                                onDeleted()
                                dismiss()
                            } else {
                                errorMessage = store.lastError ?? "删除失败，请检查 电脑连接状态。"
                            }
                        }
                    }
                    .tint(.red)
                    .fontWeight(.semibold)
                    .disabled(!confirmed || isBusy || isDeleting || isArchiving)
                }
            }
        }
    }
}

// MARK: - Folder Batch Delete Confirmation Sheet

struct DeleteFolderConversationsSheet: View {
    @Bindable var store: ApprovalStore
    let group: ConversationGroup
    let onDeleted: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false
    @State private var isDeleting = false
    @State private var progressCount = 0
    @State private var targetCount = 0
    @State private var completedDeletedIds: Set<String> = []
    @State private var failures: [String] = []

    private var remainingConversations: [ConversationSummary] {
        let liveById = Dictionary(store.conversations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return group.conversations
            .filter { !completedDeletedIds.contains($0.id) }
            .map { liveById[$0.id] ?? $0 }
    }

    private var deletableConversations: [ConversationSummary] {
        remainingConversations.filter { $0.removalBlocker == nil }
    }

    private var busyConversations: [ConversationSummary] {
        remainingConversations.filter { $0.removalBlocker != nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("永久删除文件夹内的会话")
                                .font(.headline)
                            Text("将同步删除电脑本地的会话记录与历史上下文，无法恢复。不会删除电脑上的项目代码文件夹。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("待删除文件夹") {
                    LabeledContent("文件夹") {
                        Text(group.name)
                            .lineLimit(1)
                    }
                    LabeledContent("会话总数") {
                        Text("\(group.conversations.count) 个")
                    }
                    let busy = busyConversations
                    let pending = busy.filter { $0.removalBlocker == .pendingApproval }.count
                    let running = busy.count - pending
                    if pending > 0 {
                        LabeledContent("待审批（跳过）") {
                            Text("\(pending) 个")
                                .foregroundStyle(.orange)
                        }
                    }
                    if running > 0 {
                        LabeledContent("运行中（跳过）") {
                            Text("\(running) 个")
                                .foregroundStyle(.orange)
                        }
                    }
                    if pending > 0 || running > 0 {
                        Text("请先处理待审批请求，或停止正在运行的任务，再删除对应的会话。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !deletableConversations.isEmpty && !isDeleting {
                    Section {
                        Toggle(isOn: $confirmed) {
                            Text("我已确认永久删除这 \(deletableConversations.count) 个会话，此操作不可撤销")
                                .font(.subheadline.weight(.medium))
                        }
                        .tint(.red)
                    }
                }

                if isDeleting {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在删除 \(progressCount) / \(targetCount)…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if !failures.isEmpty {
                    Section("部分会话删除失败（\(failures.count)）") {
                        ForEach(failures, id: \.self) { msg in
                            Label(msg, systemImage: "xmark.octagon.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("删除文件夹会话")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(failures.isEmpty ? "取消" : "完成") {
                        dismiss()
                    }
                    .disabled(isDeleting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isDeleting ? "删除中…" : "确认删除", role: .destructive) {
                        let targets = deletableConversations
                        guard !targets.isEmpty else { return }
                        isDeleting = true
                        progressCount = 0
                        targetCount = targets.count
                        failures = []
                        Task {
                            var deletedThisAttempt: [String] = []
                            for conv in targets {
                                defer { progressCount += 1 }
                                guard !completedDeletedIds.contains(conv.id) else { continue }
                                let live = store.conversations.first { $0.id == conv.id } ?? conv
                                if let blocker = live.removalBlocker {
                                    failures.append("\(conv.title)：\(blocker.message)")
                                    continue
                                }
                                let ok = await store.deleteConversation(id: conv.id)
                                if ok {
                                    completedDeletedIds.insert(conv.id)
                                    deletedThisAttempt.append(conv.id)
                                } else {
                                    let reason = store.lastError ?? "删除失败"
                                    failures.append("\(conv.title)：\(reason)")
                                }
                            }
                            isDeleting = false
                            if !deletedThisAttempt.isEmpty {
                                onDeleted(deletedThisAttempt)
                            }
                            if failures.isEmpty {
                                dismiss()
                            }
                        }
                    }
                    .tint(.red)
                    .fontWeight(.semibold)
                    .disabled(!confirmed || deletableConversations.isEmpty || isDeleting)
                }
            }
        }
    }
}


// MARK: - Skill Picker Sheet

struct SkillPickerSheet: View {
    @Bindable var store: ApprovalStore
    let provider: AgentProvider
    let onSelect: (SkillOption) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var allSkills: [SkillOption] = []
    @State private var isLoading = true
    @State private var failed = false
    @State private var refreshCount = 0

    private var engineName: String { provider.agentName }

    private var filteredSkills: [SkillOption] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return allSkills }
        return allSkills.filter {
            $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q)
        }
    }

    private var featuredSkills: [SkillOption] {
        filteredSkills.filter(\.isFeatured)
    }

    private var otherSkills: [SkillOption] {
        filteredSkills.filter { !$0.isFeatured }
    }

    private func friendlySubtitle(_ skill: SkillOption) -> String {
        switch skill.name {
        case "codex-swarm": return "多智能体 GPT Swarm 并行开发 + 独立旗舰验收"
        case "codex-collab": return "Antigravity 架构设计 + Codex 核心实现与严格审查"
        case "grill-me": return "动手写代码前的方案/PRD 压力测试与决策锁定"
        case "subagent-project-manager": return "日常需求与 Bug 分级推进与上下文节省"
        case "unified-coding-principles": return "谨慎推理、TDD 与极简手术刀式改动原则"
        default: return skill.description.isEmpty ? "插入 \(skill.invocation)" : skill.description
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !featuredSkills.isEmpty {
                    Section("常用协作与开发 Skill") {
                        ForEach(featuredSkills) { skill in
                            skillRow(skill, highlighted: true)
                        }
                    }
                }

                if !otherSkills.isEmpty {
                    Section("其他已安装 Skill（\(otherSkills.count)）") {
                        ForEach(otherSkills) { skill in
                            skillRow(skill, highlighted: false)
                        }
                    }
                }

                if isLoading {
                    ProgressView("正在读取技能…")
                } else if failed {
                    ContentUnavailableView("技能列表加载失败", systemImage: "wifi.exclamationmark",
                                           description: Text("请检查与电脑的连接，然后点右上角刷新。"))
                } else if filteredSkills.isEmpty {
                    ContentUnavailableView(
                        allSkills.isEmpty ? "未发现可用技能" : "没有匹配的技能",
                        systemImage: "wand.and.stars",
                        description: Text(allSkills.isEmpty ? "请检查电脑上的技能安装和桥接服务版本。" : "换个关键词试试。")
                    )
                }
            }
            .navigationTitle("\(engineName) 技能")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "搜索当前引擎的技能")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        refreshCount += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .accessibilityLabel("刷新技能")
                }
            }
            .task(id: "\(provider.rawValue):\(store.activeProfile?.id ?? ""):\(refreshCount)") {
                isLoading = true
                failed = false
                allSkills = []
                do {
                    let skills = try await store.fetchSkills(provider: provider, refresh: refreshCount > 0)
                    guard !Task.isCancelled else { return }
                    allSkills = skills
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
                isLoading = false
            }
        }
    }

    private func skillRow(_ skill: SkillOption, highlighted: Bool) -> some View {
        Button {
            onSelect(skill)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: highlighted ? "sparkles" : "wand.and.stars")
                    .font(.subheadline)
                    .foregroundStyle(highlighted ? .purple : .indigo)
                    .frame(width: 22)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(skill.invocation)
                            .font(.subheadline.weight(.semibold).monospaced())
                            .foregroundStyle(.primary)
                        if let src = skill.source, !src.isEmpty {
                            Text(src)
                                .font(.system(size: 9.5, weight: .medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text(friendlySubtitle(skill))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}


struct ExcerptNewConversationSheet: View {
    @Bindable var store: ApprovalStore
    let sourceConversation: ConversationSummary
    let targetAnswer: TranscriptItem?
    let transcriptItems: [TranscriptItem]
    let selectedModel: String?
    let onCreated: (ConversationSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var promptFocused: Bool

    @State private var titleText: String
    @State private var followUpPrompt = ""
    @State private var showFullExcerpt = false
    @State private var isCreating = false
    @State private var isLoadingTranscript = false
    @State private var loadedItems: [TranscriptItem]
    @State private var errorMessage: String?

    init(
        store: ApprovalStore,
        sourceConversation: ConversationSummary,
        targetAnswer: TranscriptItem?,
        transcriptItems: [TranscriptItem],
        selectedModel: String?,
        onCreated: @escaping (ConversationSummary) -> Void
    ) {
        self.store = store
        self.sourceConversation = sourceConversation
        self.targetAnswer = targetAnswer
        self.transcriptItems = transcriptItems
        self.selectedModel = selectedModel
        self.onCreated = onCreated
        _loadedItems = State(initialValue: transcriptItems)
        let baseTitle = sourceConversation.title.hasPrefix("分支 · ")
            ? sourceConversation.title
            : "分支 · \(sourceConversation.title)"
        _titleText = State(initialValue: baseTitle)
    }

    private var excerptTurns: [(role: String, text: String)] {
        let upToTarget: ArraySlice<TranscriptItem>
        if let targetAnswer {
            if let idx = loadedItems.firstIndex(where: { $0.id == targetAnswer.id }) {
                upToTarget = loadedItems[...idx]
            } else {
                upToTarget = [targetAnswer][...]
            }
        } else {
            upToTarget = loadedItems[...]
        }
        let textTurns = upToTarget.filter {
            ($0.role == .user || $0.role == .assistant) && $0.kind == .text
        }
        let recent = Array(textTurns.suffix(4))
        let extracted: [(role: String, text: String)] = recent.enumerated().compactMap { index, entry in
            let cleaned = cleanMessageForCopy(entry.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            let isTarget = index == recent.count - 1
            let limit = isTarget ? 1200 : 360
            let clipped = cleaned.count > limit ? String(cleaned.prefix(limit)) + "…" : cleaned
            return (entry.role == .user ? "用户" : "助手", clipped)
        }
        if !extracted.isEmpty {
            return extracted
        }
        if let preview = sourceConversation.lastMessagePreview?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preview.isEmpty {
            return [("最近摘要", preview)]
        }
        return []
    }

    private var formattedExcerpt: String {
        if excerptTurns.isEmpty {
            return "[延续自会话「\(sourceConversation.title)」]"
        }
        let body = excerptTurns
            .map { "\($0.role)：\($0.text)" }
            .joined(separator: "\n\n")
        return "[延续自会话「\(sourceConversation.title)」的上下文摘录]\n\(body)"
    }

    private var finalPrompt: String {
        let userInput = followUpPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if userInput.isEmpty {
            return "\(formattedExcerpt)\n\n---\n请基于以上上下文继续处理。"
        }
        return "\(formattedExcerpt)\n\n---\n基于以上上下文，继续处理：\n\(userInput)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("新会话标题", text: $titleText)
                    if let folder = sourceConversation.projectPath, !folder.isEmpty {
                        LabeledContent("工作目录", value: ConversationSummary.folderLabel(folder))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Agent", value: providerDisplayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("新会话信息")
                }

                Section {
                    TextField("输入新的续聊方向或追问（留空则直接延续上下文）…", text: $followUpPrompt, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($promptFocused)
                } header: {
                    Text("续聊指令")
                }

                Section {
                    DisclosureGroup(isExpanded: $showFullExcerpt) {
                        Text(formattedExcerpt)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } label: {
                        HStack(spacing: 6) {
                            if isLoadingTranscript {
                                ProgressView().controlSize(.mini)
                                Text("正在加载会话上下文…")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                Image(systemName: "doc.text")
                                    .foregroundStyle(.indigo)
                                Text(targetAnswer != nil
                                     ? "已自动摘录 \(excerptTurns.count) 条上下文（截至本条回答）"
                                     : "已自动摘录最近 \(excerptTurns.count) 条上下文")
                                    .font(.subheadline)
                            }
                        }
                    }
                } footer: {
                    Text("原会话与工作区文件均不受影响，将以摘录上下文在同目录下新建会话。")
                }

                if let errorMessage, !errorMessage.isEmpty {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(targetAnswer != nil ? "从这里摘录开新会话" : "新开分支会话")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                guard targetAnswer == nil, loadedItems.isEmpty else { return }
                isLoadingTranscript = true
                await store.loadTranscript(conversationId: sourceConversation.id)
                loadedItems = store.transcriptsByConversation[sourceConversation.id] ?? []
                isLoadingTranscript = false
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        createBranchConversation()
                    } label: {
                        if isCreating {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("创建并进入").fontWeight(.semibold)
                        }
                    }
                    .disabled(isCreating || !store.canAttemptSend)
                }
            }
            .onAppear {
                promptFocused = true
            }
        }
    }

    private var providerDisplayName: String {
        switch sourceConversation.effectiveProvider {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .deepseek: "DeepSeek"
        }
    }

    private func createBranchConversation() {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        let cleanTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleToUse = cleanTitle.isEmpty ? "分支 · \(sourceConversation.title)" : cleanTitle
        let promptToSend = finalPrompt
        let provider = sourceConversation.effectiveProvider
        let cwd = sourceConversation.projectPath
        let model = selectedModel
        Task {
            let result = await store.createConversationAndReturnId(
                prompt: promptToSend,
                title: titleToUse,
                provider: provider,
                cwd: cwd,
                model: model
            )
            isCreating = false
            if result.ok {
                if let newId = result.conversationId,
                   let found = store.conversations.first(where: { $0.id == newId }) {
                    onCreated(found)
                } else if let newId = result.conversationId {
                    let placeholder = ConversationSummary(
                        id: newId,
                        title: titleToUse,
                        projectPath: cwd,
                        runState: .running,
                        pendingApprovalCount: 0,
                        lastMessagePreview: followUpPrompt.isEmpty ? "延续上下文" : followUpPrompt,
                        updatedAt: Date(),
                        provider: provider
                    )
                    onCreated(placeholder)
                } else {
                    dismiss()
                }
            } else {
                errorMessage = store.lastError ?? "创建新会话失败，请稍后重试"
            }
        }
    }
}
