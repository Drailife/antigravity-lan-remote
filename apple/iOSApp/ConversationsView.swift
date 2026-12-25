import SwiftUI
import PhotosUI
import UIKit
import AntigravityRemoteShared

@MainActor
private func unavailableReason(
    for conversation: ConversationSummary,
    store: ApprovalStore,
    includeConnectionWarning: Bool = true
) -> String? {
        guard store.canAttemptSend else { return "请先选择并配对电脑" }
        if !store.isEffectivelyConnected {
            return includeConnectionWarning ? "实时连接未就绪 · 仍可尝试发送，失败保留草稿" : nil
        }
        switch conversation.effectiveProvider {
        case .codex:
            if !store.codexAvailable { return "尚未检测到 Codex CLI · 可尝试发送并核实结果" }
            if conversation.codexDesktop == true && store.codexDesktopAvailable == false {
                return "尚未检测到桌面连接 · 可尝试发送，失败不会自动切换 CLI"
            }
        case .deepseek:
            if !store.deepseekAvailable { return "尚未检测到 DeepSeek CLI · 可尝试发送或检查电脑端" }
        case .claude:
            if !store.claudeAvailable { return "尚未检测到 Claude Code CLI · 仍可尝试发送" }
        case .antigravity: break
        }
        return nil
    }


private enum ProviderFilter: String, CaseIterable, Identifiable {
    case all
    case antigravity
    case codex
    case claude
    case deepseek

    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .antigravity: "AGY"
        case .codex: "Codex"
        case .claude: "Claude"
        case .deepseek: "DeepSeek"
        }
    }
}

private enum SessionTarget: String, CaseIterable, Identifiable {
    case desktop
    case cli

    var id: String { rawValue }
    var label: String {
        switch self {
        case .desktop: "桌面端"
        case .cli: "CLI"
        }
    }
}

private enum ModelPreferenceStore {
    private static let convPrefix = "agy.selectedModel.conv."
    private static let providerPrefix = "agy.selectedModel.provider."

    static func model(forConversation id: String) -> String {
        UserDefaults.standard.string(forKey: convPrefix + id) ?? ""
    }

    static func setModel(_ model: String, forConversation id: String) {
        if model.isEmpty {
            UserDefaults.standard.removeObject(forKey: convPrefix + id)
        } else {
            UserDefaults.standard.set(model, forKey: convPrefix + id)
        }
    }

    static func lastModel(forProvider provider: AgentProvider) -> String {
        UserDefaults.standard.string(forKey: providerPrefix + provider.rawValue) ?? ""
    }

    static func setLastModel(_ model: String, forProvider provider: AgentProvider) {
        if model.isEmpty {
            UserDefaults.standard.removeObject(forKey: providerPrefix + provider.rawValue)
        } else {
            UserDefaults.standard.set(model, forKey: providerPrefix + provider.rawValue)
        }
    }
}

private struct ModelEffortVariant: Identifiable, Hashable {
    let effort: String
    let option: ModelOption
    var id: String { option.id }
}

private struct ModelFamilyGroup: Identifiable, Hashable {
    let name: String
    let variants: [ModelEffortVariant]
    var id: String { name }

    var hasMultipleEfforts: Bool { variants.count > 1 }

    func preferredOption(matchingEffort preferredEffort: String?) -> ModelOption {
        if let preferredEffort,
           let match = variants.first(where: { $0.effort.caseInsensitiveCompare(preferredEffort) == .orderedSame }) {
            return match.option
        }
        if let high = variants.first(where: { $0.effort.caseInsensitiveCompare("High") == .orderedSame }) {
            return high.option
        }
        if let med = variants.first(where: { $0.effort.caseInsensitiveCompare("Medium") == .orderedSame }) {
            return med.option
        }
        return variants[0].option
    }
}

private func groupModelFamilies(_ options: [ModelOption]) -> [ModelFamilyGroup] {
    let levels = ["Light", "Low", "Medium", "High", "XHigh", "Max", "Ultra", "Persistent"]
    let effortOrder = Dictionary(uniqueKeysWithValues: (levels + levels.map { $0 + " · Fast" }).enumerated().map { ($1, $0) })
    let knownEfforts = Set(effortOrder.keys.map { $0.lowercased() })
    var order: [String] = []
    var buckets: [String: [ModelEffortVariant]] = [:]

    for opt in options {
        var baseName = opt.label
        var effort = ""
        if opt.label.hasSuffix(")"),
           let openIdx = opt.label.lastIndex(of: "(") {
            let inside = String(opt.label[opt.label.index(after: openIdx)..<opt.label.index(before: opt.label.endIndex)])
                .trimmingCharacters(in: .whitespaces)
            if knownEfforts.contains(inside.lowercased()) {
                baseName = String(opt.label[..<openIdx]).trimmingCharacters(in: .whitespaces)
                effort = inside
            }
        }
        if buckets[baseName] == nil { order.append(baseName) }
        buckets[baseName, default: []].append(ModelEffortVariant(effort: effort, option: opt))
    }

    return order.compactMap { name in
        guard let list = buckets[name], !list.isEmpty else { return nil }
        let sorted = list.sorted { a, b in
            (effortOrder[a.effort] ?? 99) < (effortOrder[b.effort] ?? 99)
        }
        return ModelFamilyGroup(name: name, variants: sorted)
    }
}

private func resolveModelSelection(id: String, in families: [ModelFamilyGroup]) -> (family: ModelFamilyGroup, variant: ModelEffortVariant)? {
    guard !id.isEmpty else { return nil }
    for family in families {
        if let variant = family.variants.first(where: { $0.option.id == id }) {
            return (family, variant)
        }
    }
    return nil
}

private func formattedModelDisplayName(id: String, options: [ModelOption]) -> String {
    if id.isEmpty { return "选择模型" }
    let families = groupModelFamilies(options)
    if let resolved = resolveModelSelection(id: id, in: families) {
        if resolved.family.hasMultipleEfforts && !resolved.variant.effort.isEmpty {
            return "\(resolved.family.name) · \(resolved.variant.effort)"
        }
        return resolved.family.name
    }
    return options.first(where: { $0.id == id })?.label ?? id
}

private func compactRelativeTime(_ date: Date) -> String {
    let seconds = max(0, Int(Date().timeIntervalSince(date)))
    if seconds < 60 { return "刚刚" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)分钟前" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)小时前" }
    let days = hours / 24
    if days < 7 { return "\(days)天前" }
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd"
    return formatter.string(from: date)
}

private func decodeIdSet(_ raw: String) -> Set<String> {
    Set(raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty })
}

private func encodeIdSet(_ set: Set<String>) -> String {
    set.sorted().joined(separator: "\n")
}

struct ConversationsView: View {
    @Bindable var store: ApprovalStore
    @Bindable var draftStore: ChatDraftStore
    @Binding var selectedTab: Int

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage("selectedProviderFilter") private var selectedProviderFilterRaw = ProviderFilter.all.rawValue
    @State private var searchText = ""
    @AppStorage("groupByFolder") private var groupByFolder = true
    @AppStorage("pinnedConversationIds") private var pinnedIdsRaw = ""
    @AppStorage("collapsedFolderIds") private var collapsedFoldersRaw = ""
    @State private var showNewConversationSheet = false
    @State private var newConversationInitialCwd: String?
    @State private var showProjectFilesSheet = false
    @State private var projectFilesInitialPath: String?
    @State private var projectFilesInitialTab: ProjectBrowserTab = .files
    @State private var quotaSheetTab: QuotaProviderTab?
    @State private var navigatedConversation: ConversationSummary?
    @State private var pendingDeleteConversation: ConversationSummary?
    @State private var pendingDeleteFolder: ConversationGroup?
    @State private var pendingRenameConversation: ConversationSummary?
    @State private var pendingCodexBranchConversation: ConversationSummary?
    @State private var pendingExcerptBranchConversation: ConversationSummary?
    @State private var branchErrorMessage: String?
    @State private var isForkingDesktopSession = false
    @State private var openSwipedRowId: String?
    @State private var renameDraft = ""
    @State private var selectedBentoFolderId: String?
    @State private var showAllBentoFolders = false

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    private var pinnedIds: Set<String> { decodeIdSet(pinnedIdsRaw) }
    private var collapsedFolders: Set<String> {
        ConversationGroup.migratedCollapsedIDs(decodeIdSet(collapsedFoldersRaw), rows: store.conversations)
    }

    private var pendingActionCount: Int {
        store.pendingApprovals.count + store.pendingQuestions.count
    }

    private var filter: ProviderFilter {
        get { ProviderFilter(rawValue: selectedProviderFilterRaw) ?? .all }
        nonmutating set { selectedProviderFilterRaw = newValue.rawValue }
    }

    private var filterOptions: [ThemedProviderFilterOption] {
        ([ProviderFilter.all] + store.agents.enabled.compactMap { ProviderFilter(rawValue: $0.rawValue) })
            .map { ThemedProviderFilterOption(id: $0.rawValue, label: $0.label) }
    }

    private var filterIdBinding: Binding<String> {
        Binding(
            get: { filter.rawValue },
            set: { filter = ProviderFilter(rawValue: $0) ?? .all }
        )
    }

    private var filteredConversations: [ConversationSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let enabled = store.agents.enabled
        return store.conversations.filter { conv in
            guard enabled.contains(conv.effectiveProvider) else { return false }
            let matchesProvider: Bool = switch filter {
            case .all: true
            case .antigravity: conv.effectiveProvider == .antigravity
            case .codex: conv.effectiveProvider == .codex
            case .claude: conv.effectiveProvider == .claude
            case .deepseek: conv.effectiveProvider == .deepseek
            }
            guard matchesProvider else { return false }
            guard !q.isEmpty else { return true }
            if conv.title.lowercased().contains(q) { return true }
            if (conv.lastMessagePreview ?? "").lowercased().contains(q) { return true }
            if conv.groupDisplayName.lowercased().contains(q) { return true }
            if (conv.projectPath ?? "").lowercased().contains(q) { return true }
            let providerName: String = switch conv.effectiveProvider {
            case .codex: "codex"
            case .claude: "claude code"
            case .deepseek: "deepseek dsh"
            case .antigravity: "antigravity"
            }
            return providerName.contains(q)
        }
    }

    private var pinnedConversations: [ConversationSummary] {
        filteredConversations.filter { pinnedIds.contains($0.id) }
    }

    private var unpinnedConversations: [ConversationSummary] {
        filteredConversations.filter { !pinnedIds.contains($0.id) }
    }

    private var folderGroups: [ConversationGroup] {
        ConversationGroup.grouped(unpinnedConversations)
    }

    private var activeBentoGroup: ConversationGroup? {
        guard let selectedBentoFolderId else { return nil }
        return folderGroups.first(where: { $0.id == selectedBentoFolderId })
    }

    private var bentoStreamConversations: [ConversationSummary] {
        if let group = activeBentoGroup {
            return group.conversations
        }
        return unpinnedConversations
    }

    private func openNewConversation(initialCwd: String? = nil) {
        newConversationInitialCwd = initialCwd
        showNewConversationSheet = true
    }

    private func openProjectFiles(initialPath: String? = nil, tab: ProjectBrowserTab = .files) {
        projectFilesInitialPath = initialPath
        projectFilesInitialTab = tab
        showProjectFilesSheet = true
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: uiTheme == .ideTree ? 12 : 14) {
                    if pendingActionCount > 0 {
                        ThemedPendingActionBanner(count: pendingActionCount, palette: palette) {
                            selectedTab = 1
                        }
                    }

                    if store.activeProfile != nil {
                        ThemedTopTelemetryBar(store: store, palette: palette) { tab in
                            quotaSheetTab = tab
                            if store.quotaUsage == nil {
                                Task { await store.refreshQuota() }
                            }
                        }
                    }

                    if uiTheme != .workspaceBento {
                        ThemedProviderFilterBar(
                            options: filterOptions,
                            selectedId: filterIdBinding,
                            palette: palette
                        )
                    }

                    if filteredConversations.isEmpty {
                        emptyStateCard
                    } else {
                        if !pinnedConversations.isEmpty {
                            pinnedSectionCard
                        }

                        switch uiTheme {
                        case .modularCards:
                            if groupByFolder {
                                let collapsed = collapsedFolders
                                ForEach(folderGroups) { group in
                                    ModularFolderCardView(
                                        group: group,
                                        isCollapsed: collapsed.contains(group.id),
                                        palette: palette,
                                        onToggle: { toggleFolder(group.id) },
                                        onNewInFolder: { path in openNewConversation(initialCwd: path) },
                                        onOpenGit: { path in openProjectFiles(initialPath: path, tab: .git) },
                                        onDeleteFolder: { target in pendingDeleteFolder = target }
                                    ) { conv in
                                        conversationActionRow(conv, showFolder: false, isPinned: false)
                                    }
                                }
                            } else {
                                flatConversationListCard(
                                    title: pinnedConversations.isEmpty ? nil : "最近会话",
                                    conversations: unpinnedConversations
                                )
                            }

                        case .workspaceBento:
                            if groupByFolder && !folderGroups.isEmpty {
                                WorkspaceBentoFolderGrid(
                                    groups: folderGroups,
                                    selectedGroupId: $selectedBentoFolderId,
                                    showAllFolders: $showAllBentoFolders,
                                    palette: palette,
                                    onNewInFolder: { path in openNewConversation(initialCwd: path) },
                                    onOpenFiles: { path in openProjectFiles(initialPath: path, tab: .files) },
                                    onOpenGit: { path in openProjectFiles(initialPath: path, tab: .git) },
                                    onDeleteFolder: { target in pendingDeleteFolder = target }
                                )
                            }

                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    Text(activeBentoGroup?.name ?? "会话列表")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(bentoStreamConversations.count)")
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(palette.elevated, in: Capsule())
                                    Spacer()
                                }

                                ThemedProviderFilterBar(
                                    options: filterOptions,
                                    selectedId: filterIdBinding,
                                    palette: palette
                                )

                                ForEach(bentoStreamConversations) { conv in
                                    conversationActionRow(
                                        conv,
                                        showFolder: activeBentoGroup == nil,
                                        isPinned: false,
                                        showEngineChip: true,
                                        horizontalPadding: 14,
                                        verticalPadding: 12,
                                        cornerRadius: palette.rowRadius
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: palette.rowRadius, style: .continuous)
                                            .stroke(
                                                conv.pendingApprovalCount > 0 ? Color.orange.opacity(0.42) : palette.border,
                                                lineWidth: conv.pendingApprovalCount > 0 ? 1.0 : 0.8
                                            )
                                    )
                                    .shadow(color: palette.shadow, radius: 6, y: 2)
                                }
                            }

                        case .ideTree:
                            if groupByFolder {
                                let collapsed = collapsedFolders
                                ForEach(folderGroups) { group in
                                    IDETreeFolderGroupView(
                                        group: group,
                                        isCollapsed: collapsed.contains(group.id),
                                        palette: palette,
                                        onToggle: { toggleFolder(group.id) },
                                        onNewInFolder: { path in openNewConversation(initialCwd: path) },
                                        onOpenGit: { path in openProjectFiles(initialPath: path, tab: .git) },
                                        onDeleteFolder: { target in pendingDeleteFolder = target }
                                    ) { conv in
                                        ideTreeRow(conv, showFolder: false)
                                    }
                                }
                            } else {
                                VStack(spacing: 8) {
                                    ForEach(unpinnedConversations) { conv in
                                        let hasPending = conv.pendingApprovalCount > 0
                                        ideTreeRow(conv, showFolder: true)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .stroke(hasPending ? Color.orange.opacity(0.45) : palette.border, lineWidth: 0.85)
                                            )
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 76)
            }
            .background(ThemeCanvasBackdrop(palette: palette))
            .overlay(alignment: .bottom) {
                SlimFloatingTabBar(
                    selectedTab: $selectedTab,
                    pendingCount: pendingActionCount,
                    palette: palette
                )
            }
            .animation(nil, value: store.conversations)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索会话、项目或消息")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(item: $navigatedConversation) { conv in
                ConversationDetailView(store: store, draftStore: draftStore, conversation: conv)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            groupByFolder.toggle()
                        }
                    } label: {
                        Image(systemName: groupByFolder ? "folder.fill" : "clock")
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(palette.accent)
                    }
                    .accessibilityLabel(groupByFolder ? "切换为按时间排序" : "切换为按项目分组")
                }
                ToolbarItem(placement: .principal) {
                    GlobalConnectionStrip(store: store, palette: palette) {
                        selectedTab = 2
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        openProjectFiles(initialPath: activeBentoGroup?.primaryProjectPath)
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .accessibilityLabel("查看项目文件")
                    .disabled(store.activeProfile == nil)

                    Button {
                        openNewConversation(initialCwd: activeBentoGroup?.primaryProjectPath)
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(palette.accent)
                    }
                    .disabled(store.activeProfile == nil)
                }
            }
            .onChange(of: store.agents.enabled) { _, enabled in
                if let agent = AgentProvider(rawValue: filter.rawValue), !enabled.contains(agent) {
                    filter = .all
                }
            }
            .onChange(of: store.activeProfile?.id) { _, _ in
                selectedBentoFolderId = nil
                openSwipedRowId = nil
            }
            .onChange(of: selectedProviderFilterRaw) { _, _ in
                openSwipedRowId = nil
            }
            .task(id: store.activeProfile?.id) {
                if let agent = AgentProvider(rawValue: filter.rawValue), !store.agents.enabled.contains(agent) {
                    filter = .all
                }
                guard store.activeProfile != nil else { return }
                // 切换设备即发起 HTTP 刷新，不等待实时连接建立。
                async let stateTask: Void = store.refreshAll()
                async let quotaTask: Void = store.refreshQuota(force: true)
                async let metaTask: Void = store.refreshModelsAndWorkspaces(force: true)
                _ = await (stateTask, quotaTask, metaTask)
            }
            .task(id: store.connectionState) {
                if case .connected = store.connectionState {
                    async let quotaTask: Void = store.refreshQuota()
                    async let metaTask: Void = store.refreshModelsAndWorkspaces()
                    _ = await (quotaTask, metaTask)
                }
            }
            .refreshable {
                openSwipedRowId = nil
                await store.refreshAll()
                async let quotaTask: Void = store.refreshQuota(force: true)
                async let metaTask: Void = store.refreshModelsAndWorkspaces(force: true)
                _ = await (quotaTask, metaTask)
            }
            .sheet(isPresented: $showNewConversationSheet) {
                NewConversationSheet(
                    store: store,
                    defaultProvider: AgentProvider(rawValue: filter.rawValue) ?? store.agents.defaultProvider,
                    initialCwd: newConversationInitialCwd
                ) { created in
                    navigatedConversation = created
                }
            }
            .sheet(isPresented: $showProjectFilesSheet) {
                ProjectFilesSheet(store: store, initialPath: projectFilesInitialPath, initialTab: projectFilesInitialTab)
            }
            .sheet(item: $quotaSheetTab) { tab in
                QuotaDetailSheet(
                    usage: store.quotaUsage,
                    isLoading: store.isLoadingQuota,
                    agents: store.agents,
                    initialTab: tab,
                    onRefresh: {
                        Task { await store.refreshQuota(force: true) }
                    }
                )
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $pendingDeleteConversation) { conv in
                DeleteConversationSheet(store: store, conversation: conv) {
                    cleanupLocalConversationState(conv.id)
                }
                .presentationDetents([.fraction(0.68), .large])
            }
            .sheet(item: $pendingDeleteFolder) { group in
                DeleteFolderConversationsSheet(store: store, group: group) { deletedIds in
                    for id in deletedIds {
                        cleanupLocalConversationState(id)
                    }
                    if selectedBentoFolderId == group.id {
                        selectedBentoFolderId = nil
                    }
                }
                .presentationDetents([.fraction(0.72), .large])
            }
            .sheet(item: $pendingExcerptBranchConversation) { conv in
                ExcerptNewConversationSheet(
                    store: store,
                    sourceConversation: conv,
                    targetAnswer: nil,
                    transcriptItems: store.transcriptsByConversation[conv.id] ?? [],
                    selectedModel: nil
                ) { created in
                    pendingExcerptBranchConversation = nil
                    navigatedConversation = created
                }
            }
            .alert(
                "创建分支继续聊？",
                isPresented: Binding(
                    get: { pendingCodexBranchConversation != nil },
                    set: { if !$0 { pendingCodexBranchConversation = nil } }
                ),
                presenting: pendingCodexBranchConversation
            ) { conv in
                Button("分支续聊") {
                    forkCodexDesktopConversation(conv)
                }
                .disabled(isForkingDesktopSession)
                Button("取消", role: .cancel) {}
            } message: { conv in
                Text("将从「\(conv.title)」新建分支会话继续对话，原桌面会话与工作区文件不受影响。")
            }
            .alert(
                "新开分支失败",
                isPresented: Binding(
                    get: { branchErrorMessage != nil },
                    set: { if !$0 { branchErrorMessage = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(branchErrorMessage ?? "")
            }
            .alert(
                "重命名会话",
                isPresented: Binding(
                    get: { pendingRenameConversation != nil },
                    set: { if !$0 { pendingRenameConversation = nil } }
                ),
                presenting: pendingRenameConversation
            ) { conv in
                TextField("输入新标题", text: $renameDraft)
                Button("取消", role: .cancel) {}
                Button("保存") {
                    let targetTitle = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !targetTitle.isEmpty else { return }
                    Task {
                        _ = await store.renameConversation(id: conv.id, title: targetTitle)
                    }
                }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: { _ in
                Text("将同步更新电脑桌面端的会话名称。")
            }
        }
    }

    private var emptyStateCard: some View {
        let emptyTitle: String = if !searchText.isEmpty {
            "没有匹配的会话"
        } else {
            switch filter {
            case .codex: "暂无 Codex 会话"
            case .claude: "暂无 Claude Code 会话"
            case .deepseek: "暂无 DeepSeek 会话"
            default: "暂无活跃会话"
            }
        }
        return ContentUnavailableView(
            emptyTitle,
            systemImage: searchText.isEmpty ? "bubble.left.and.bubble.right" : "magnifyingglass",
            description: Text(searchText.isEmpty
                              ? "连接电脑后会自动同步已启用的 Agent 会话，或点击右上角 + 发起新任务。"
                              : "换个关键词试试，或清空搜索条件。")
        )
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
        .background(palette.card, in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
    }

    private var pinnedSectionCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(palette.accent)
                Text("已置顶")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
                Text("\(pinnedConversations.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06), in: Capsule())
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(palette.elevated)

            Divider().overlay(palette.hairline)

            VStack(spacing: 0) {
                ForEach(Array(pinnedConversations.enumerated()), id: \.element.id) { idx, conv in
                    conversationActionRow(conv, showFolder: true, isPinned: true)
                    if idx < pinnedConversations.count - 1 {
                        Divider()
                            .overlay(palette.hairline)
                            .padding(.leading, 59)
                    }
                }
            }
            .background(palette.card)
        }
        .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.accent.opacity(0.24), lineWidth: 0.9)
        )
        .shadow(color: palette.shadow, radius: 6, y: 2)
    }

    private func flatConversationListCard(title: String?, conversations: [ConversationSummary]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 0) {
                ForEach(Array(conversations.enumerated()), id: \.element.id) { idx, conv in
                    conversationActionRow(conv, showFolder: true, isPinned: false)
                    if idx < conversations.count - 1 {
                        Divider()
                            .overlay(palette.hairline)
                            .padding(.leading, 59)
                    }
                }
            }
            .background(palette.card)
            .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.8)
            )
            .shadow(color: palette.shadow, radius: 6, y: 2)
        }
    }

    private func cleanupLocalConversationState(_ convId: String) {
        var pins = pinnedIds
        if pins.remove(convId) != nil {
            pinnedIdsRaw = encodeIdSet(pins)
        }
        let d = draftStore.draft(hostId: store.activeProfile?.id, conversationId: convId)
        draftStore.clearSentSnapshot(
            sentText: d.text.trimmingCharacters(in: .whitespacesAndNewlines),
            sentImageIds: Set(d.images.map(\.id)),
            hostId: store.activeProfile?.id,
            conversationId: convId
        )
    }

    private func ideTreeRowBackground(hasPending: Bool) -> Color {
        if hasPending {
            return palette.isDark ? Color.orange.opacity(0.08) : Color.orange.opacity(0.06)
        }
        return palette.card
    }

    @ViewBuilder
    private func ideTreeRow(_ conv: ConversationSummary, showFolder: Bool) -> some View {
        conversationActionRow(
            conv,
            showFolder: showFolder,
            isPinned: false,
            horizontalPadding: 12,
            verticalPadding: 10,
            rowBackground: ideTreeRowBackground(hasPending: conv.pendingApprovalCount > 0),
            cornerRadius: 11
        )
    }

    @ViewBuilder
    private func conversationActionRow(
        _ conv: ConversationSummary,
        showFolder: Bool,
        isPinned: Bool,
        showEngineChip: Bool = false,
        horizontalPadding: CGFloat = 14,
        verticalPadding: CGFloat = 10,
        rowBackground: Color? = nil,
        cornerRadius: CGFloat = 0
    ) -> some View {
        SwipeableConversationRow(
            rowId: conv.id,
            openRowId: $openSwipedRowId,
            isPinned: isPinned,
            rowBackground: rowBackground ?? palette.card,
            cornerRadius: cornerRadius,
            onTap: {
                navigatedConversation = conv
            },
            onTogglePin: {
                withAnimation(.snappy(duration: 0.24)) {
                    togglePin(conv.id)
                }
            },
            onBranch: {
                triggerBranch(for: conv)
            },
            onArchive: {
                archiveConversation(conv)
            },
            onDelete: {
                pendingDeleteConversation = conv
            }
        ) {
            ConversationRowView(
                conversation: conv,
                showFolder: showFolder,
                showEngineChip: showEngineChip,
                theme: uiTheme,
                isDark: palette.isDark,
                draftPreview: draftStore.draftPreview(hostId: store.activeProfile?.id, conversationId: conv.id),
                unavailableReason: unavailableReason(for: conv, store: store, includeConnectionWarning: false)
            )
            .equatable()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
        }
        .contextMenu {
            Button {
                withAnimation(.snappy(duration: 0.24)) {
                    togglePin(conv.id)
                }
            } label: {
                Label(isPinned ? "取消置顶" : "置顶会话", systemImage: isPinned ? "pin.slash" : "pin")
            }
            Button {
                triggerBranch(for: conv)
            } label: {
                Label("新开分支", systemImage: "arrow.triangle.branch")
            }
            Button {
                renameDraft = conv.title
                pendingRenameConversation = conv
            } label: {
                Label("重命名会话…", systemImage: "pencil")
            }
            if let path = conv.projectPath, !path.isEmpty {
                Button {
                    openProjectFiles(initialPath: path, tab: .files)
                } label: {
                    Label("查看项目文件", systemImage: "doc.text.magnifyingglass")
                }
                Button {
                    openProjectFiles(initialPath: path, tab: .git)
                } label: {
                    Label("查看 Git 提交记录", systemImage: "clock.arrow.circlepath")
                }
            }
            Button {
                archiveConversation(conv)
            } label: {
                Label("归档会话", systemImage: "archivebox")
            }
            Divider()
            Button(role: .destructive) {
                pendingDeleteConversation = conv
            } label: {
                Label("删除会话…", systemImage: "trash")
            }
        }
    }

    private func archiveConversation(_ conv: ConversationSummary) {
        Task {
            if await store.archiveConversation(id: conv.id) {
                cleanupLocalConversationState(conv.id)
            }
        }
    }

    private func triggerBranch(for conv: ConversationSummary) {
        if conv.codexDesktop == true {
            pendingCodexBranchConversation = conv
        } else {
            pendingExcerptBranchConversation = conv
        }
    }

    private func forkCodexDesktopConversation(_ conv: ConversationSummary) {
        guard !isForkingDesktopSession else { return }
        isForkingDesktopSession = true
        Task {
            let result = await store.openDesktopSession(id: conv.id, fork: true)
            isForkingDesktopSession = false
            if let created = result {
                navigatedConversation = created
            } else {
                branchErrorMessage = store.lastError ?? "创建分支会话失败，请检查电脑端连接状态。"
            }
        }
    }

    private func togglePin(_ id: String) {
        var set = pinnedIds
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
        pinnedIdsRaw = encodeIdSet(set)
    }

    private func toggleFolder(_ id: String) {
        withAnimation(.snappy(duration: 0.22)) {
            var set = collapsedFolders
            if set.contains(id) { set.remove(id) } else { set.insert(id) }
            collapsedFoldersRaw = encodeIdSet(set)
        }
    }
}

private struct GlobalConnectionStrip: View {
    @Bindable var store: ApprovalStore
    let palette: ThemePalette
    let onTap: () -> Void

    private var dotColor: Color {
        if store.isEffectivelyConnected { return .green }
        switch store.connectionState {
        case .connected: return .green
        case .connecting, .reconnecting: return .orange
        case .disconnected: return .red
        }
    }

    private var displayHostName: String {
        store.activeDisplayName
    }

    private var pillLabel: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .shadow(color: dotColor.opacity(palette.isDark ? 0.65 : 0.3), radius: 2.5)
            Text(displayHostName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text("· \(store.connectionChannelLabel)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            if store.rules?.autoApproveSafe == true {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(palette.accent)
            }
            if !store.savedProfiles.isEmpty {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5.5)
        .background(palette.card, in: Capsule())
        .overlay(Capsule().stroke(palette.border, lineWidth: 0.8))
    }

    var body: some View {
        if store.savedProfiles.isEmpty {
            Button(action: onTap) {
                pillLabel
            }
            .buttonStyle(.plain)
        } else {
            CompactPopoverButton(arrowEdge: .top, width: 192) { dismiss, dismissThen in
                CompactMenuSectionHeader("切换已绑定设备")
                ForEach(store.savedProfiles) { profile in
                    let isActive = store.activeProfile?.id == profile.id
                    CompactMenuRow(
                        profile.displayName,
                        systemImage: isActive ? "desktopcomputer" : "macbook",
                        isSelected: isActive
                    ) {
                        dismiss()
                        if !isActive {
                            store.connect(profile: profile)
                        }
                    }
                }
                CompactMenuDivider()
                CompactMenuRow("设备与网络设置…", systemImage: "gearshape") {
                    dismissThen { onTap() }
                }
            } label: {
                pillLabel
            }
        }
    }
}

// MARK: - Strict Delete Confirmation Sheet

private struct DeleteConversationSheet: View {
    @Bindable var store: ApprovalStore
    let conversation: ConversationSummary
    let onDeleted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false
    @State private var isDeleting = false
    @State private var isArchiving = false
    @State private var errorMessage: String?

    private var isBusy: Bool {
        conversation.runState == .running || conversation.runState == .cancelling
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

                if isBusy {
                    Section {
                        Label("该会话当前正在运行中，请先停止任务后再删除。", systemImage: "hand.raised.fill")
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
                            isArchiving = true
                            self.errorMessage = nil
                            Task {
                                let ok = await store.archiveConversation(id: conversation.id)
                                isArchiving = false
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
                        .disabled(isDeleting || isArchiving)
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
                        isDeleting = true
                        errorMessage = nil
                        Task {
                            let ok = await store.deleteConversation(id: conversation.id)
                            isDeleting = false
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

private struct DeleteFolderConversationsSheet: View {
    @Bindable var store: ApprovalStore
    let group: ConversationGroup
    let onDeleted: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmed = false
    @State private var isDeleting = false
    @State private var progressCount = 0
    @State private var deletedIds: [String] = []
    @State private var failures: [String] = []

    private var deletableConversations: [ConversationSummary] {
        group.conversations.filter { $0.runState != .running && $0.runState != .cancelling }
    }

    private var busyConversations: [ConversationSummary] {
        group.conversations.filter { $0.runState == .running || $0.runState == .cancelling }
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
                            Text("永久删除文件夹内所有会话")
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
                    if !busyConversations.isEmpty {
                        LabeledContent("运行中（跳过）") {
                            Text("\(busyConversations.count) 个")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if deletableConversations.isEmpty {
                    Section {
                        Label("该文件夹下的会话都在运行中，请先停止任务后再删除。", systemImage: "hand.raised.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else {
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
                            Text("正在删除 \(progressCount) / \(deletableConversations.count)…")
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
                        if !deletedIds.isEmpty { onDeleted(deletedIds) }
                        dismiss()
                    }
                    .disabled(isDeleting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isDeleting ? "删除中…" : "确认删除", role: .destructive) {
                        isDeleting = true
                        progressCount = 0
                        deletedIds = []
                        failures = []
                        let targets = deletableConversations
                        Task {
                            for conv in targets {
                                let ok = await store.deleteConversation(id: conv.id)
                                progressCount += 1
                                if ok {
                                    deletedIds.append(conv.id)
                                } else {
                                    let reason = store.lastError ?? "删除失败"
                                    failures.append("\(conv.title)：\(reason)")
                                }
                            }
                            isDeleting = false
                            if !deletedIds.isEmpty {
                                onDeleted(deletedIds)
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

// MARK: - New Conversation Sheet (Folder + Model + Mode)

private struct NewConversationSheet: View {
    @Bindable var store: ApprovalStore
    let defaultProvider: AgentProvider
    var initialCwd: String? = nil
    let onCreated: (ConversationSummary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var provider: AgentProvider = .antigravity
    @State private var target: SessionTarget = .desktop
    @State private var title = ""
    @State private var prompt = ""
    @State private var cwd = ""
    @State private var selectedModel = ""
    @State private var sandbox = "workspace-write"
    @State private var showFolderPicker = false
    @State private var showSkillPicker = false
    @State private var insertedSkill: SkillOption?
    @State private var pendingImages: [PendingDraftImage] = []
    @State private var photoPickerItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker = false
    @State private var screenshotsOnly = false
    @State private var showCameraPicker = false
    @State private var previewingPendingImage: PendingImagePreviewTarget?
    @State private var isCreating = false
    @State private var createError: String?

    @State private var projects: [CodexProject]?
    @State private var projectChoice: String?
    @State private var loadingProjects = false
    @State private var projectRefresh = 0
    @State private var showProjects = false

    private var usesDesktopProjects: Bool { provider == .codex && target == .desktop }
    private var projectMatches: [CodexProject] { CodexProject.matching(projects ?? [], cwd: cwd) }

    private var projectSelection: String? {
        guard usesDesktopProjects, !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let projectChoice { return projectChoice }
        let matches = projectMatches
        if matches.count == 1 { return "id:" + matches[0].id }
        return projects != nil && matches.isEmpty ? "folder" : nil
    }

    private var folderBinding: Binding<String> {
        Binding(get: { cwd }, set: { path in
            if path != cwd { projectChoice = nil }
            cwd = path
        })
    }

    @ViewBuilder private var projectControls: some View {
        if let projects {
            if !projects.isEmpty {
                Button {
                    showProjects = true
                } label: {
                    Label("选择桌面项目", systemImage: "folder.badge.gearshape")
                }
            }
            if !cwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let matches = projectMatches
                Picker("归入项目", selection: Binding(
                    get: { projectSelection ?? "" },
                    set: { projectChoice = $0.isEmpty ? nil : $0 }
                )) {
                    if matches.count > 1 { Text("请选择项目").tag("") }
                    ForEach(matches) { project in
                        Text(project.name).tag("id:" + project.id)
                    }
                    Text("仅使用文件夹").tag("folder")
                    if matches.isEmpty {
                        Text("新建桌面项目").tag("create")
                    }
                }
                .pickerStyle(.menu)
                if projectSelection == "create" {
                    Text("发起时将在 Codex 桌面创建「\(ConversationSummary.folderLabel(cwd))」项目。")
                        .font(.caption).foregroundStyle(.secondary)
                } else if matches.count > 1 && projectSelection == nil {
                    Text("多个项目共用这个文件夹，请选择归属。")
                        .font(.caption).foregroundStyle(.orange)
                } else if projectSelection == "folder" {
                    Text("会话使用此目录，在桌面「最近」中显示。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if loadingProjects {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在读取桌面项目…").font(.caption).foregroundStyle(.secondary)
            }
        } else {
            Button("未读取到桌面项目，点此重试") { projectRefresh += 1 }
                .font(.caption)
        }
    }

    private var modelOptions: [ModelOption] {
        switch provider {
        case .codex: store.availableModels.codex.filter { target == .cli || !$0.id.hasSuffix(":fast") }
        case .claude: store.availableModels.effectiveClaude
        case .antigravity: store.availableModels.antigravity
        case .deepseek: store.availableModels.effectiveDeepSeek
        }
    }

    private var quickFolders: [WorkspaceFolder] {
        if !store.workspaces.isEmpty {
            return Array(store.workspaces.prefix(8))
        }
        var seen: Set<String> = []
        var out: [WorkspaceFolder] = []
        for conv in store.conversations where store.agents.enabled.contains(conv.effectiveProvider) {
            guard let path = conv.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !path.isEmpty, seen.insert(path).inserted else { continue }
            out.append(WorkspaceFolder(path: path, name: ConversationSummary.folderLabel(path)))
            if out.count >= 8 { break }
        }
        return out
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("AI 引擎与运行方式") {
                    Picker("AI 引擎", selection: $provider) {
                        ForEach(store.agents.enabled, id: \.self) { agent in
                            Text(agent.agentName).tag(agent)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: provider) { _, newProvider in
                        if let insertedSkill {
                            prompt = insertedSkill.removingPrefix(from: prompt)
                            self.insertedSkill = nil
                        }
                        target = store.agents.cli.contains(newProvider) ? .cli : .desktop
                        selectedModel = ModelPreferenceStore.lastModel(forProvider: newProvider)
                        if target == .desktop && selectedModel.hasSuffix(":fast") { selectedModel.removeLast(5) }
                    }

                    if provider != .deepseek && provider != .claude {
                        Picker("运行方式", selection: $target) {
                            ForEach(SessionTarget.allCases) { item in
                                Text(item.label).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    Text(modeHint)
                        .onChange(of: target) { _, mode in
                            if mode == .desktop && selectedModel.hasSuffix(":fast") { selectedModel.removeLast(5) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("工作文件夹") {
                    if usesDesktopProjects { projectControls }
                    HStack {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.blue)
                        TextField("选择或输入电脑文件夹路径", text: folderBinding)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .font(.subheadline)
                        if !cwd.isEmpty {
                            Button {
                                folderBinding.wrappedValue = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if !quickFolders.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(quickFolders) { folder in
                                    let isSelected = cwd == folder.path
                                    Button {
                                        folderBinding.wrappedValue = folder.path
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "folder")
                                                .font(.caption2)
                                            Text(folder.name)
                                                .font(.caption.weight(isSelected ? .semibold : .regular))
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.12),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if store.workspaces.count > 4 {
                        Button {
                            showFolderPicker = true
                        } label: {
                            Label("浏览全部 电脑文件夹（\(store.workspaces.count)）", systemImage: "folder.badge.gearshape")
                                .font(.subheadline)
                        }
                    }
                }

                Section("模型设置") {
                    let families = groupModelFamilies(modelOptions)
                    let resolved = resolveModelSelection(id: selectedModel, in: families)
                    Picker("模型", selection: Binding(
                        get: { resolved?.family.name ?? "" },
                        set: { newFamilyName in
                            if let family = families.first(where: { $0.name == newFamilyName }) {
                                selectedModel = family.preferredOption(matchingEffort: resolved?.variant.effort).id
                            }
                        }
                    )) {
                        if resolved == nil {
                            Text(modelOptions.isEmpty ? "暂无模型" : "请选择模型").tag("").disabled(true)
                        }
                        ForEach(families) { family in
                            let exhausted = isModelFamilyExhausted(
                                familyName: family.name,
                                provider: provider,
                                usage: store.quotaUsage
                            )
                            Text(exhausted ? "\(family.name)（额度已用完）" : family.name).tag(family.name)
                        }
                    }

                    if modelOptions.isEmpty {
                        Button("重新获取模型") {
                            Task { await store.refreshModelsAndWorkspaces(force: true) }
                        }
                    }
                    if let activeFamily = resolved?.family, activeFamily.hasMultipleEfforts {
                        Picker("思考强度", selection: $selectedModel) {
                            ForEach(activeFamily.variants) { variant in
                                Text(variant.effort.isEmpty ? variant.option.label : variant.effort)
                                    .tag(variant.option.id)
                            }
                        }
                        .pickerStyle(.menu)
                        if provider == .codex { Text(target == .cli ? "Light 为低强度，Fast 会增加用量" : "Light 为低强度，桌面会话的 Fast 由电脑端控制").font(.caption).foregroundStyle(.secondary) }
                    }

                    if provider == .codex && target == .cli {
                        Picker("沙箱权限", selection: $sandbox) {
                            Text("读写工作区 (workspace-write)").tag("workspace-write")
                            Text("仅只读分析 (read-only)").tag("read-only")
                        }
                    }
                }

                Section("任务内容") {
                    TextField("标题（可选）", text: $title)
                    Button {
                        showSkillPicker = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .foregroundStyle(.purple)
                            Text("插入当前引擎的 Skill")
                                .font(.subheadline)
                                .foregroundStyle(.purple)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Menu {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button {
                                showCameraPicker = true
                            } label: {
                                Label("拍照上传", systemImage: "camera")
                            }
                        }
                        Button {
                            screenshotsOnly = true
                            showPhotoPicker = true
                        } label: {
                            Label("插入手机截图", systemImage: "iphone")
                        }
                        Button {
                            screenshotsOnly = false
                            showPhotoPicker = true
                        } label: {
                            Label("从相册选择", systemImage: "photo.on.rectangle")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .foregroundStyle(.indigo)
                            Text("插入图片")
                                .font(.subheadline)
                                .foregroundStyle(.indigo)
                            Spacer()
                            if !pendingImages.isEmpty {
                                Text("\(pendingImages.count)/4")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .disabled(isCreating || pendingImages.count >= 4)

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
                                            pendingImages.removeAll { $0.id == img.id }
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
                            .padding(.vertical, 2)
                        }
                    }

                    ZStack(alignment: .topLeading) {
                        if prompt.isEmpty {
                            Text("输入你想让 AI 完成的任务…")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 4)
                        }
                        TextEditor(text: $prompt)
                            .frame(minHeight: 120)
                    }
                    .font(.subheadline)
                }

                if let createError {
                    Section {
                        Label(createError, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(isCreating)
            .navigationTitle("新建会话")
            .task(id: "\(store.activeProfile?.id ?? "")/\(usesDesktopProjects)/\(projectRefresh)") {
                projects = nil
                projectChoice = nil
                loadingProjects = usesDesktopProjects
                guard usesDesktopProjects else { return }
                let result = await store.fetchCodexProjects()
                guard !Task.isCancelled else { return }
                projects = result
                loadingProjects = false
            }
            .onChange(of: store.activeProfile?.id) { _, _ in
                cwd = ""
                projects = nil
                projectChoice = nil
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isCreating)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isCreating ? "发起中…" : "发起") {
                        submit()
                    }
                    .fontWeight(.semibold)
                    .disabled(isCreating || (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty))
                }
            }
            .task {
                provider = defaultProvider
                target = store.agents.cli.contains(defaultProvider) ? .cli : .desktop
                selectedModel = ModelPreferenceStore.lastModel(forProvider: defaultProvider)
                if target == .desktop && selectedModel.hasSuffix(":fast") { selectedModel.removeLast(5) }
                await store.refreshModelsAndWorkspaces()
                if cwd.isEmpty {
                    if let initialCwd, !initialCwd.isEmpty {
                        cwd = initialCwd
                    } else if let first = quickFolders.first {
                        cwd = first.path
                    }
                }
            }
            .sheet(isPresented: $showProjects) {
                NavigationStack {
                    DesktopProjectPicker(projects: projects ?? []) { project, root in
                        cwd = root
                        projectChoice = "id:" + project.id
                        createError = nil
                    }
                }
            }
            .sheet(isPresented: $showFolderPicker) {
                FolderPickerSheet(workspaces: store.workspaces, selectedPath: folderBinding)
            }
            .sheet(isPresented: $showSkillPicker) {
                SkillPickerSheet(store: store, provider: provider) { skill in
                    prompt = skill.inserting(into: prompt, replacing: insertedSkill)
                    insertedSkill = skill
                }
                .presentationDetents([.medium, .large])
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $photoPickerItems,
                maxSelectionCount: max(1, 4 - pendingImages.count),
                matching: screenshotsOnly ? .screenshots : .images
            )
            .onChange(of: photoPickerItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                let picked = newItems
                photoPickerItems = []
                Task {
                    var loaded: [PendingDraftImage] = []
                    for item in picked {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let compressed = PendingDraftImage.compress(data) {
                            loaded.append(compressed)
                        }
                    }
                    if loaded.count < picked.count {
                        createError = "部分图片加载失败，请重新选择"
                    }
                    for img in loaded where pendingImages.count < 4 {
                        pendingImages.append(img)
                    }
                }
            }
            .fullScreenCover(isPresented: $showCameraPicker) {
                CameraImagePicker { captured in
                    showCameraPicker = false
                    guard let captured,
                          let jpeg = captured.jpegData(compressionQuality: 0.9),
                          let compressed = PendingDraftImage.compress(jpeg) else { return }
                    if pendingImages.count < 4 {
                        pendingImages.append(compressed)
                    }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(item: $previewingPendingImage) { target in
                LocalFullScreenImageViewer(
                    image: target.image,
                    onDelete: {
                        pendingImages.removeAll { $0.id == target.id }
                    },
                    onDismiss: {
                        previewingPendingImage = nil
                    }
                )
            }
        }
    }

    private var modeHint: String {
        switch (provider, target) {
        case (.antigravity, .desktop):
            "通过 Antigravity 桌面端发起新会话，会在 电脑桌面端同步显示并支持持续双向追问。"
        case (.antigravity, .cli):
            "通过官方 agy CLI 在指定文件夹内独立运行，关闭桌面端时也可用。"
        case (.codex, .desktop):
            "通过本机 Codex 桌面端守护服务（app-server）新建线程，与桌面端共享会话记录。"
        case (.codex, .cli):
            "通过本机 codex exec 在指定文件夹与沙箱内后台执行，结果实时流式同步。"
        case (.deepseek, _):
            "通过本机 DeepSeek Harness（dsh headless）在所选文件夹直接运行，会话实时同步到桌面端。"
        case (.claude, _):
            "通过本机 Claude Code CLI（claude -p）在所选文件夹后台执行，支持多轮追问与远程审批。"
        }
    }

    private func submit() {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let imagesToSend = pendingImages
        guard !trimmedPrompt.isEmpty || !imagesToSend.isEmpty else { return }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if usesDesktopProjects && projectMatches.count > 1 && projectSelection == nil {
            createError = "多个项目共用此目录，请选择归属或仅使用文件夹。"
            return
        }
        guard let chosenModel = modelOptions.first(where: { $0.id == selectedModel })?.id else {
            createError = "请先选择可用模型"
            return
        }
        let selection = projectSelection
        let host = store.activeProfile?.id
        isCreating = true
        createError = nil
        ModelPreferenceStore.setLastModel(chosenModel, forProvider: provider)
        Task {
            var uploaded: [TranscriptImage] = []
            for img in imagesToSend {
                guard host == store.activeProfile?.id else { isCreating = false; return }
                if let item = await store.uploadMedia(
                    data: img.jpegData,
                    mimeType: "image/jpeg",
                    conversationId: nil
                ) {
                    uploaded.append(item)
                } else {
                    createError = store.lastError ?? "图片上传失败"
                    isCreating = false
                    return
                }
            }
            guard host == store.activeProfile?.id else { isCreating = false; return }
            let result = await store.createConversationAndReturnId(
                prompt: trimmedPrompt,
                title: trimmedTitle.isEmpty ? nil : trimmedTitle,
                provider: provider,
                cwd: trimmedCwd.isEmpty ? nil : trimmedCwd,
                sandbox: provider == .codex ? sandbox : nil,
                model: chosenModel,
                target: provider == .claude ? "cli" : target.rawValue,
                codexProject: selection,
                images: uploaded
            )
            isCreating = false
            guard host == store.activeProfile?.id else { return }
            if result.ok {
                let fallbackTitle = trimmedPrompt.isEmpty
                    ? (uploaded.count > 1 ? "[图片×\(uploaded.count)]" : "[图片]")
                    : String(trimmedPrompt.prefix(40))
                let targetConv: ConversationSummary?
                if let newId = result.conversationId {
                    ModelPreferenceStore.setModel(chosenModel, forConversation: newId)
                    targetConv = store.conversations.first(where: { $0.id == newId })
                        ?? ConversationSummary(
                            id: newId,
                            title: trimmedTitle.isEmpty ? fallbackTitle : trimmedTitle,
                            projectPath: trimmedCwd.isEmpty ? nil : trimmedCwd,
                            runState: .running,
                            pendingApprovalCount: 0,
                            lastMessagePreview: trimmedPrompt.isEmpty ? fallbackTitle : trimmedPrompt,
                            updatedAt: Date(),
                            provider: provider
                        )
                } else {
                    targetConv = nil
                }
                dismiss()
                if let targetConv {
                    onCreated(targetConv)
                }
            } else {
                if selection == "create" { projectRefresh += 1 }
                createError = store.lastError ?? "发起任务失败，请检查 电脑端连接。"
            }
        }
    }
}

private struct DesktopProjectPicker: View {
    let projects: [CodexProject]
    let choose: (CodexProject, String) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(projects) { project in
                ForEach(project.roots, id: \.self) { root in
                    if search.isEmpty || project.name.localizedCaseInsensitiveContains(search)
                        || root.localizedCaseInsensitiveContains(search) {
                        Button {
                            choose(project, root)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Label(project.name, systemImage: "folder")
                                    .foregroundStyle(.primary)
                                Text(root)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Codex 桌面项目")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
        }
        .searchable(text: $search, prompt: "搜索项目或文件夹")
    }
}

private struct FolderPickerSheet: View {
    let workspaces: [WorkspaceFolder]
    @Binding var selectedPath: String
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss

    private var filtered: [WorkspaceFolder] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return workspaces }
        return workspaces.filter {
            $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List(filtered) { folder in
                Button {
                    selectedPath = folder.path
                    dismiss()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "folder.fill")
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.name)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(folder.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        if selectedPath == folder.path {
                            Image(systemName: "checkmark")
                                .font(.subheadline.bold())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "搜索文件夹名称或路径")
            .navigationTitle("选择工作文件夹")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Conversation Row

struct ConversationRowView: View, @MainActor Equatable {
    let conversation: ConversationSummary
    var showFolder: Bool = true
    var showEngineChip: Bool = false
    var theme: AppUITheme = .modularCards
    var isDark: Bool = false
    var draftPreview: String? = nil
    var unavailableReason: String? = nil

    static func == (lhs: ConversationRowView, rhs: ConversationRowView) -> Bool {
        lhs.conversation == rhs.conversation &&
        lhs.showFolder == rhs.showFolder &&
        lhs.showEngineChip == rhs.showEngineChip &&
        lhs.theme == rhs.theme &&
        lhs.isDark == rhs.isDark &&
        lhs.draftPreview == rhs.draftPreview &&
        lhs.unavailableReason == rhs.unavailableReason
    }

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            ZStack {
                if theme == .ideTree {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(providerTint.opacity(isDark ? 0.18 : 0.13))
                        .frame(width: 30, height: 30)
                    Image(systemName: providerIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(providerTint)
                } else {
                    Circle()
                        .fill(providerTint.opacity(isDark ? 0.18 : 0.14))
                        .frame(width: 34, height: 34)
                    Image(systemName: providerIcon)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(providerTint)
                    Circle()
                        .fill(stateColor)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().stroke(isDark ? Color(red: 0.10, green: 0.11, blue: 0.14) : Color.white, lineWidth: 1.5))
                        .offset(x: 12, y: 12)
                }
            }
            .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(conversation.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if conversation.pendingApprovalCount > 0 {
                        Text("\(conversation.pendingApprovalCount) 待审")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(isDark ? 0.24 : 0.18), in: Capsule())
                            .foregroundStyle(.orange)
                    } else if conversation.runState == .running {
                        HStack(spacing: 4) {
                            if theme == .modularCards {
                                ProgressView()
                                    .controlSize(.mini)
                            }
                            Text("运行中")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(theme == .ideTree ? Color.cyan : Color.blue)
                        }
                        .padding(.horizontal, theme == .modularCards ? 0 : 7)
                        .padding(.vertical, theme == .modularCards ? 0 : 2)
                        .background(
                            theme == .modularCards
                                ? Color.clear
                                : (theme == .ideTree ? Color.cyan : Color.blue).opacity(isDark ? 0.18 : 0.12),
                            in: Capsule()
                        )
                    } else {
                        Text(compactRelativeTime(conversation.updatedAt))
                            .font(theme == .ideTree ? .system(size: 11, design: .monospaced) : .caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                if let draftPreview, !draftPreview.isEmpty {
                    HStack(spacing: 4) {
                        Text("[草稿]")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        Text(draftPreview)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if let preview = conversation.lastMessagePreview, !preview.isEmpty {
                    Text(stripMarkdownForPreview(preview))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(theme == .ideTree ? 1 : 2)
                }

                if let unavailableReason {
                    Label(unavailableReason, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if showFolder || showEngineChip {
                    HStack(spacing: 6) {
                        if showFolder {
                            Label(conversation.groupDisplayName, systemImage: "folder.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05), in: Capsule())
                        }
                        if showEngineChip {
                            Text(providerBadgeLabel)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.05), in: Capsule())
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.vertical, 1)
    }

    private var providerBadgeLabel: String {
        switch conversation.effectiveProvider {
        case .codex: "Codex"
        case .claude: "Claude"
        case .deepseek: "DeepSeek"
        case .antigravity: "AGY"
        }
    }

    private var providerIcon: String {
        switch conversation.effectiveProvider {
        case .codex: "terminal.fill"
        case .claude: "command.circle.fill"
        case .deepseek: "cpu.fill"
        case .antigravity: "sparkles"
        }
    }

    private var providerTint: Color {
        switch conversation.effectiveProvider {
        case .codex: .mint
        case .claude: .orange
        case .deepseek: .cyan
        case .antigravity: .indigo
        }
    }

    private var stateColor: Color {
        switch conversation.runState {
        case .running: .blue
        case .waitingApproval: .orange
        case .cancelling: .red
        case .idle: .gray.opacity(0.5)
        }
    }
}

// MARK: - Skill Picker Sheet

private struct SkillPickerSheet: View {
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

private struct PendingImagePreviewTarget: Identifiable {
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
                .disabled(!store.canAttemptSend || openingThread)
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
        guard !text.isEmpty || !imagesToSend.isEmpty, !isSending, store.canAttemptSend else { return }
        guard let modelToUse = activeModelSelection?.variant.option.id else {
            actionError = modelOptions.isEmpty ? "未获取到模型，请点击刷新模型" : "请先选择可用模型"
            return
        }
        ModelPreferenceStore.setModel(modelToUse, forConversation: snapshotConv)
        draftStore.setSending(true, hostId: snapshotHost, conversationId: snapshotConv)
        actionError = nil
        let expectedTurn = mode == .takeover ? takeoverTurn : nil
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
                        .disabled(!currentDraft.hasContent || isSending || !store.canAttemptSend)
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
                        disabled: isSending || pendingImages.count >= 4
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
                        let picked = newItems
                        let targetHost = hostId
                        let targetConv = conversation.id
                        photoPickerItems = []
                        Task {
                            var loaded: [PendingDraftImage] = []
                            for item in picked {
                                if let data = try? await item.loadTransferable(type: Data.self),
                                   let compressed = PendingDraftImage.compress(data) {
                                    loaded.append(compressed)
                                }
                            }
                            if loaded.count < picked.count && targetHost == hostId && targetConv == conversation.id {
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
            await store.loadTranscript(conversationId: conversation.id)
            scrollToBottomTrigger += 1
            await store.subscribeTranscript(conversationId: conversation.id)
        }
        .onDisappear {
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

private struct CameraImagePicker: UIViewControllerRepresentable {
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

private struct ExcerptNewConversationSheet: View {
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
