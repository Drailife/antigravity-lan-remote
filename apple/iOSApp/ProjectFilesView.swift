import SwiftUI
import UIKit
import AntigravityRemoteShared

private func formatByteSize(_ bytes: Int) -> String {
    if bytes < 1024 { return "\(bytes) B" }
    let kb = Double(bytes) / 1024.0
    if kb < 1024 { return String(format: "%.1f KB", kb) }
    return String(format: "%.2f MB", kb / 1024.0)
}

private func iconForFile(_ name: String) -> (symbol: String, color: Color) {
    let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
    switch ext {
    case "swift": return ("swift", .orange)
    case "js", "mjs", "cjs", "ts", "tsx", "jsx": return ("chevron.left.forwardslash.chevron.right", .yellow)
    case "py": return ("terminal", .blue)
    case "md", "txt", "rst": return ("doc.plaintext", .indigo)
    case "json", "yml", "yaml", "toml", "plist", "xml": return ("curlybraces", .purple)
    case "sh", "zsh", "ps1", "bat": return ("apple.terminal", .green)
    case "css", "scss", "html": return ("globe", .cyan)
    default: return ("doc.text", .secondary)
    }
}

enum ProjectBrowserTab: String, CaseIterable, Identifiable {
    case files
    case git

    var id: String { rawValue }

    var label: String {
        switch self {
        case .files: "项目文件"
        case .git: "Git 提交"
        }
    }
}

struct ProjectFilesSheet: View {
    @Bindable var store: ApprovalStore
    let initialPath: String?
    var initialTab: ProjectBrowserTab = .files
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let initialPath, !initialPath.isEmpty {
                    ProjectBrowserView(store: store, directoryPath: initialPath, initialTab: initialTab)
                } else {
                    ProjectWorkspaceListView(store: store, initialTab: initialTab)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

struct ProjectBrowserView: View {
    @Bindable var store: ApprovalStore
    let directoryPath: String
    @State private var activeTab: ProjectBrowserTab
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme

    init(store: ApprovalStore, directoryPath: String, initialTab: ProjectBrowserTab = .files) {
        self.store = store
        self.directoryPath = directoryPath
        _activeTab = State(initialValue: initialTab)
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("查看模式", selection: $activeTab) {
                ForEach(ProjectBrowserTab.allCases) { tab in
                    Text(tab.label).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(palette.canvas)

            if activeTab == .files {
                ProjectDirectoryView(store: store, directoryPath: directoryPath)
            } else {
                GitHistoryView(store: store, directoryPath: directoryPath)
            }
        }
        .navigationTitle(URL(fileURLWithPath: directoryPath).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ProjectWorkspaceListView: View {
    @Bindable var store: ApprovalStore
    @State private var selectedTab: ProjectBrowserTab
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var searchText = ""

    init(store: ApprovalStore, initialTab: ProjectBrowserTab = .files) {
        self.store = store
        _selectedTab = State(initialValue: initialTab)
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    private var workspaces: [WorkspaceFolder] {
        let base: [WorkspaceFolder]
        if !store.workspaces.isEmpty {
            base = store.workspaces
        } else {
            var seen: Set<String> = []
            var list: [WorkspaceFolder] = []
            for conv in store.conversations {
                guard let path = conv.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !path.isEmpty, seen.insert(path).inserted else { continue }
                list.append(WorkspaceFolder(path: path, name: URL(fileURLWithPath: path).lastPathComponent))
            }
            base = list
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
            $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q)
        }
    }

    var body: some View {
        List {
            Section {
                Picker("打开方式", selection: $selectedTab) {
                    ForEach(ProjectBrowserTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            }

            Section {
                ForEach(workspaces) { ws in
                    NavigationLink {
                        ProjectBrowserView(store: store, directoryPath: ws.path, initialTab: selectedTab)
                    } label: {
                        HStack(spacing: 11) {
                            let accent = palette.folderAccent(for: ws.path)
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(accent.opacity(palette.isDark ? 0.20 : 0.14))
                                    .frame(width: 32, height: 32)
                                Image(systemName: uiTheme == .ideTree ? "folder" : "folder.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(accent)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ws.name)
                                    .font(.subheadline.weight(.semibold))
                                Text(ws.path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            } header: {
                Text("选择项目文件夹")
            } footer: {
                Text("为节省流量，仅支持查看 ≤ 5 MB 的纯文本/代码文件与 ≤ 10 MB 的图片，敏感凭证与二进制文件已自动屏蔽。")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(selectedTab == .git ? "Git 提交记录" : "项目文件")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索项目目录…")
        .task {
            if store.workspaces.isEmpty {
                await store.refreshModelsAndWorkspaces()
            }
        }
    }
}

struct ProjectDirectoryView: View {
    @Bindable var store: ApprovalStore
    let directoryPath: String

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var listing: ProjectDirectoryListing?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var searchText = ""

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    private var filteredEntries: [ProjectFileEntry] {
        let all = listing?.entries ?? []
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.lowercased().contains(q) }
    }

    var body: some View {
        Group {
            if isLoading && listing == nil {
                ProgressView("正在读取目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, listing == nil {
                ContentUnavailableView(
                    "无法读取目录",
                    systemImage: "folder.badge.questionmark",
                    description: Text(errorMessage)
                )
            } else {
                List {
                    if filteredEntries.isEmpty {
                        ContentUnavailableView(
                            searchText.isEmpty ? "目录为空" : "没有匹配的文件",
                            systemImage: "doc.text.magnifyingglass"
                        )
                    } else {
                        Section {
                            ForEach(filteredEntries) { entry in
                                if entry.isDirectory {
                                    NavigationLink {
                                        ProjectDirectoryView(store: store, directoryPath: entry.path)
                                    } label: {
                                        HStack(spacing: 10) {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .fill(palette.accent.opacity(palette.isDark ? 0.20 : 0.13))
                                                    .frame(width: 26, height: 26)
                                                Image(systemName: uiTheme == .ideTree ? "folder" : "folder.fill")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(palette.accent)
                                            }
                                            Text(entry.name)
                                                .font(.subheadline.weight(.medium))
                                                .lineLimit(1)
                                        }
                                    }
                                } else if entry.isText && !entry.tooLarge {
                                    NavigationLink {
                                        ProjectTextFileViewer(store: store, filePath: entry.path, fileName: entry.name)
                                    } label: {
                                        fileRowContent(entry)
                                    }
                                } else if entry.effectiveIsImage && !entry.tooLarge {
                                    NavigationLink {
                                        ProjectImageFileViewer(
                                            store: store,
                                            filePath: entry.path,
                                            fileName: entry.name,
                                            fileSize: entry.size
                                        )
                                    } label: {
                                        fileRowContent(entry)
                                    }
                                } else {
                                    fileRowContent(entry)
                                        .opacity(0.6)
                                }
                            }
                        } header: {
                            Text(listing?.path ?? directoryPath)
                                .font(.caption2.monospaced())
                                .textCase(nil)
                                .lineLimit(2)
                        } footer: {
                            Text("仅支持查看 ≤ 5 MB 文本/代码（gzip 省流）与 ≤ 10 MB 图片（缩略图优先）。")
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(palette.canvas.ignoresSafeArea())
                .refreshable {
                    await load()
                }
            }
        }
        .navigationTitle(listing?.name ?? URL(fileURLWithPath: directoryPath).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "过滤当前目录文件…")
        .task(id: directoryPath) {
            await load()
        }
    }

    @ViewBuilder
    private func fileRowContent(_ entry: ProjectFileEntry) -> some View {
        let icon = iconForFile(entry.name)
        HStack(spacing: 10) {
            Image(systemName: entry.effectiveIsImage ? "photo" : (entry.isText ? icon.symbol : "doc.fill"))
                .font(.subheadline)
                .foregroundStyle(entry.effectiveIsImage ? .pink : (entry.isText ? icon.color : .secondary))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(formatByteSize(entry.size))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if entry.tooLarge {
                Text(entry.effectiveIsImage ? "超过 10 MB 限制" : "超过 5 MB 限制")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.red.opacity(0.14), in: Capsule())
                    .foregroundStyle(.red)
            } else if !entry.isText && !entry.effectiveIsImage {
                Text("非文本")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            listing = try await store.fetchProjectFiles(path: directoryPath)
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}

private struct ProjectTextFileViewer: View {
    @Bindable var store: ApprovalStore
    let filePath: String
    let fileName: String

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme
    @State private var file: ProjectTextFile?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var wrapLines = true
    @State private var showLineNumbers = true
    @State private var searchQuery = ""
    @State private var copied = false

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    private var indexedLines: [(num: Int, text: String)] {
        guard let content = file?.content else { return [] }
        let raw = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return raw.enumerated().map { ($0.offset + 1, String($0.element)) }
        }
        return raw.enumerated().compactMap { idx, line in
            let str = String(line)
            return str.lowercased().contains(q) ? (idx + 1, str) : nil
        }
    }

    var body: some View {
        Group {
            if isLoading && file == nil {
                ProgressView("正在加载文件…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, file == nil {
                ContentUnavailableView(
                    "无法查看文件",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if let file {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Label(formatByteSize(file.size), systemImage: "doc.text")
                        Text("·")
                        Text("\(file.lineCount) 行")
                        Spacer()
                        Text("上限 5 MB")
                            .foregroundStyle(.tertiary)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(palette.elevated)
                    Divider()

                    if indexedLines.isEmpty {
                        ContentUnavailableView(
                            searchQuery.isEmpty ? "空文件" : "未找到包含「\(searchQuery)」的行",
                            systemImage: "text.magnifyingglass"
                        )
                    } else if wrapLines {
                        ScrollView {
                            codeLinesStack
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                        }
                    } else {
                        ScrollView([.vertical, .horizontal]) {
                            codeLinesStack
                                .padding(.horizontal, 10)
                                .padding(.vertical, 10)
                        }
                    }
                }
                .background(palette.canvas)
            }
        }
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchQuery, prompt: "在文件内搜索关键词…")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                CompactPopoverButton(arrowEdge: .top, width: 146) { _, _ in
                    CompactMenuRow("自动换行", systemImage: "text.word.spacing", isSelected: wrapLines) {
                        wrapLines.toggle()
                    }
                    CompactMenuRow("显示行号", systemImage: "list.number", isSelected: showLineNumbers) {
                        showLineNumbers.toggle()
                    }
                } label: {
                    Image(systemName: "textformat.size")
                }

                if let content = file?.content {
                    Button {
                        UIPasteboard.general.string = content
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                }
            }
        }
        .task(id: filePath) {
            isLoading = true
            errorMessage = nil
            do {
                file = try await store.readProjectTextFile(path: filePath)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private var codeLinesStack: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(indexedLines, id: \.num) { item in
                HStack(alignment: .top, spacing: 8) {
                    if showLineNumbers {
                        Text("\(item.num)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .frame(minWidth: 32, alignment: .trailing)
                    }
                    Text(item.text.isEmpty ? " " : item.text)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: !wrapLines, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: wrapLines ? .infinity : nil, alignment: .leading)
                }
            }
        }
    }
}

private struct ProjectImageFileViewer: View {
    @Bindable var store: ApprovalStore
    let filePath: String
    let fileName: String
    let fileSize: Int

    @State private var image: UIImage?
    @State private var isLoading = true
    @State private var isHD = false
    @State private var isLoadingHD = false
    @State private var errorMessage: String?
    @State private var showFullScreen = false

    var body: some View {
        Group {
            if isLoading && image == nil {
                ProgressView("正在加载图片…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, image == nil {
                ContentUnavailableView(
                    "无法查看图片",
                    systemImage: "photo.badge.exclamationmark",
                    description: Text(errorMessage)
                )
            } else if let image {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Label(formatByteSize(fileSize), systemImage: "photo")
                        Text("·")
                        Text(isHD ? "高清原图" : "省流预览")
                        Spacer()
                        Text("上限 10 MB")
                            .foregroundStyle(.tertiary)
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color(.secondarySystemGroupedBackground))
                    Divider()

                    GeometryReader { geo in
                        ScrollView([.vertical, .horizontal]) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                                .frame(minWidth: geo.size.width, minHeight: geo.size.height)
                                .onTapGesture {
                                    showFullScreen = true
                                }
                        }
                    }
                    .background(Color(.systemGroupedBackground))
                }
            }
        }
        .navigationTitle(fileName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !isHD && image != nil {
                    Button {
                        Task { await loadHD() }
                    } label: {
                        if isLoadingHD {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("原图")
                                .font(.caption.bold())
                        }
                    }
                    .disabled(isLoadingHD)
                }
                if image != nil {
                    Button {
                        showFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showFullScreen) {
            if let image {
                LocalFullScreenImageViewer(image: image) {
                    showFullScreen = false
                }
            }
        }
        .task(id: filePath) {
            isLoading = true
            errorMessage = nil
            if let data = await store.loadMedia(path: filePath, thumbnail: true),
               let decoded = UIImage(data: data) {
                image = decoded
                isHD = fileSize <= 150 * 1024
            } else {
                errorMessage = "图片超过 10 MB 限制或无法读取。"
            }
            isLoading = false
        }
    }

    private func loadHD() async {
        isLoadingHD = true
        if let data = await store.loadMedia(path: filePath, thumbnail: false),
           let decoded = UIImage(data: data) {
            image = decoded
            isHD = true
        }
        isLoadingHD = false
    }
}
