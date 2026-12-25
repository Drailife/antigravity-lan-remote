import SwiftUI
import AntigravityRemoteShared

struct ConversationsView: View {
    @Bindable var store: ApprovalStore
    @Bindable var draftStore: ChatDraftStore
    @Binding var selectedTab: Int
    @Binding var requestedConversation: ConversationNavigationRequest?
    @Binding var notice: String?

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
    @State private var navigatedHostId: String?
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
        let filter = self.filter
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
        let pinned = pinnedIds
        let filtered = filteredConversations
        let pinnedConversations = filtered.filter { pinned.contains($0.id) }
        let unpinnedConversations = filtered.filter { !pinned.contains($0.id) }
        let groups = groupByFolder || selectedBentoFolderId != nil ? ConversationGroup.grouped(unpinnedConversations) : []
        let activeGroup = groups.first { $0.id == selectedBentoFolderId }
        let showFolder = activeGroup == nil
        let bentoStreamConversations = activeGroup?.conversations ?? unpinnedConversations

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

                    if filtered.isEmpty {
                        emptyStateCard
                    } else {
                        if !pinnedConversations.isEmpty {
                            pinnedSectionCard(pinnedConversations)
                        }

                        switch uiTheme {
                        case .modularCards:
                            if groupByFolder {
                                let collapsed = collapsedFolders
                                ForEach(groups) { group in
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
                            if groupByFolder && !groups.isEmpty {
                                WorkspaceBentoFolderGrid(
                                    groups: groups,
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
                                    Text(activeGroup?.name ?? "会话列表")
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
                                        showFolder: showFolder,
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
                                ForEach(groups) { group in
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
                        openProjectFiles(initialPath: activeGroup?.primaryProjectPath)
                    } label: {
                        Image(systemName: "doc.text.magnifyingglass")
                            .symbolRenderingMode(.hierarchical)
                    }
                    .accessibilityLabel("查看项目文件")
                    .disabled(store.activeProfile == nil)

                    Button {
                        openNewConversation(initialCwd: activeGroup?.primaryProjectPath)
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
                    showConversation(created)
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
                    showConversation(created)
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
        .task(id: requestedConversation) { [request = requestedConversation] in
            guard let request, !Task.isCancelled else { return }
            resolveRequestedConversation(request)
            guard requestedConversation == request else { return }
            if store.activeProfile != nil { await store.refreshAll() }
            guard !Task.isCancelled else { return }
            resolveRequestedConversation(request, didRefresh: true)
        }
        .onChange(of: store.conversations) { _, _ in
            resolveRequestedConversation(requestedConversation)
        }
        .onChange(of: store.connectionState) { _, _ in
            resolveRequestedConversation(requestedConversation)
        }
        .onChange(of: store.activeProfile?.id) { _, hostId in
            selectedBentoFolderId = nil
            openSwipedRowId = nil
            if navigatedHostId != hostId { navigatedConversation = nil }
            resolveRequestedConversation(requestedConversation)
        }
        .onChange(of: selectedTab) { _, tab in
            if tab != 0 { requestedConversation = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .dismissAppModals)) { _ in
            showNewConversationSheet = false
            showProjectFilesSheet = false
            quotaSheetTab = nil
            pendingDeleteConversation = nil
            pendingDeleteFolder = nil
            pendingExcerptBranchConversation = nil
            pendingRenameConversation = nil
            pendingCodexBranchConversation = nil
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

    private func pinnedSectionCard(_ pinnedConversations: [ConversationSummary]) -> some View {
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
        let hostId = store.activeProfile?.id
        SwipeableConversationRow(
            rowId: conv.id,
            openRowId: $openSwipedRowId,
            isPinned: isPinned,
            rowBackground: rowBackground ?? palette.card,
            cornerRadius: cornerRadius,
            onTap: {
                showConversation(conv)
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
                archiveConversation(conv, hostId: hostId)
            },
            onDelete: {
                pendingDeleteConversation = removableConversation(id: conv.id, hostId: hostId)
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
                archiveConversation(conv, hostId: hostId)
            } label: {
                Label("归档会话", systemImage: "archivebox")
            }
            .disabled(conv.isBusyForListRemoval)
            Divider()
            Button(role: .destructive) {
                pendingDeleteConversation = removableConversation(id: conv.id, hostId: hostId)
            } label: {
                Label("删除会话…", systemImage: "trash")
            }
            .disabled(conv.isBusyForListRemoval)
        }
    }

    private func removableConversation(id: String, hostId: String?) -> ConversationSummary? {
        guard hostId == store.activeProfile?.id,
              let current = store.conversations.first(where: { $0.id == id }) else { return nil }
        guard !current.isBusyForListRemoval else {
            notice = "会话正在运行、取消或等待审批，请在任务结束后再归档或删除。"
            return nil
        }
        return current
    }

    private func archiveConversation(_ conv: ConversationSummary, hostId: String?) {
        Task {
            guard removableConversation(id: conv.id, hostId: hostId) != nil else { return }
            if await store.archiveConversation(id: conv.id), store.activeProfile?.id == hostId {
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
        let hostId = store.activeProfile?.id
        isForkingDesktopSession = true
        Task {
            defer { isForkingDesktopSession = false }
            guard store.activeProfile?.id == hostId else { return }
            let result = await store.openDesktopSession(id: conv.id, fork: true)
            guard store.activeProfile?.id == hostId else { return }
            if let created = result {
                showConversation(created)
            } else {
                branchErrorMessage = store.lastError ?? "创建分支会话失败，请检查电脑端连接状态。"
            }
        }
    }

    private func showConversation(_ conversation: ConversationSummary) {
        navigatedHostId = store.activeProfile?.id
        navigatedConversation = conversation
    }

    private func resolveRequestedConversation(_ request: ConversationNavigationRequest?, didRefresh: Bool = false) {
        guard let request, requestedConversation == request else { return }
        switch request.resolve(
            activeHostId: store.activeProfile?.id,
            connectionState: store.connectionState,
            conversations: store.conversations,
            didRefresh: didRefresh
        ) {
        case .waiting:
            return
        case let .open(conversation):
            showConversation(conversation)
        case .missing:
            if store.isEffectivelyConnected || !store.conversations.isEmpty {
                notice = "当前电脑的会话列表中找不到此会话。"
            } else {
                notice = "无法打开通知中的会话，请检查电脑连接后重试。"
            }
        case .hostChanged:
            break
        }
        requestedConversation = nil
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

extension ConversationSummary {
    var isBusyForListRemoval: Bool {
        runState == .running || runState == .cancelling || runState == .waitingApproval || pendingApprovalCount > 0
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

