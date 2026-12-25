import SwiftUI
import Observation
import PhotosUI
import UIKit
import AntigravityRemoteShared

@MainActor
@Observable
final class DraftPhotoLoader {
    private(set) var loadingPhotoCount: Int = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    func load(
        _ items: [PhotosPickerItem],
        onLoaded: @escaping @MainActor ([PendingDraftImage], Bool) -> Void
    ) {
        guard !items.isEmpty, task == nil else { return }
        loadingPhotoCount += items.count
        task = Task {
            defer {
                loadingPhotoCount -= items.count
                task = nil
            }
            var loaded: [PendingDraftImage] = []
            for item in items {
                guard !Task.isCancelled else { return }
                let data = try? await item.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                if let data, let image = PendingDraftImage.compress(data) {
                    loaded.append(image)
                }
            }
            onLoaded(loaded, loaded.count < items.count)
        }
    }

    func cancel() {
        task?.cancel()
    }
}

// MARK: - New Conversation Sheet (Folder + Model + Mode)

struct NewConversationSheet: View {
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
    @State private var photoLoader = DraftPhotoLoader()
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

    private var hasPendingPhotos: Bool {
        photoLoader.loadingPhotoCount > 0 || !photoPickerItems.isEmpty
    }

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
                    .disabled(isCreating || hasPendingPhotos || pendingImages.count >= 4)

                    if hasPendingPhotos {
                        ProgressView("正在载入图片…")
                            .controlSize(.small)
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
                resetPhotoLoading()
                cwd = ""
                projects = nil
                projectChoice = nil
            }
            .onDisappear { resetPhotoLoading() }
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
                    .disabled(isCreating || hasPendingPhotos
                        || (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && pendingImages.isEmpty))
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
                let host = store.activeProfile?.id
                photoPickerItems = []
                guard !isCreating else { return }
                photoLoader.load(newItems) { loaded, hadFailures in
                    guard host == store.activeProfile?.id, !isCreating else { return }
                    if hadFailures {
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

    private func resetPhotoLoading() {
        photoLoader.cancel()
        photoLoader = DraftPhotoLoader()
        photoPickerItems = []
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
        guard !isCreating, !hasPendingPhotos else { return }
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

struct DesktopProjectPicker: View {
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

struct FolderPickerSheet: View {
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

