import SwiftUI
import UIKit
import AntigravityRemoteShared

// MARK: - Date Formatting

private func formatCommitRelativeDate(_ iso: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    guard let date else { return String(iso.prefix(10)) }
    return compactTimeLabel(date)
}

private func formatCommitFullDate(_ iso: String) -> String {
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = parser.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    guard let date else { return iso }
    let fmt = DateFormatter()
    fmt.dateFormat = "yyyy-MM-dd HH:mm"
    return fmt.string(from: date)
}

// MARK: - Git History View

struct GitHistoryView: View {
    @Bindable var store: ApprovalStore
    let directoryPath: String

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme

    @State private var response: GitLogResponse?
    @State private var commits: [GitCommitSummary] = []
    @State private var hasMore = false
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var searchText = ""

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    private var filteredCommits: [GitCommitSummary] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return commits }
        return commits.filter {
            $0.subject.lowercased().contains(q)
                || $0.shortHash.lowercased().contains(q)
                || $0.author.lowercased().contains(q)
                || $0.refs.contains(where: { $0.lowercased().contains(q) })
        }
    }

    var body: some View {
        Group {
            if isLoading && response == nil {
                ProgressView("正在读取 Git 提交记录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, response == nil {
                ContentUnavailableView(
                    "无法读取 Git 记录",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if let response, !response.isGitRepo {
                ContentUnavailableView(
                    "当前目录不是 Git 仓库",
                    systemImage: "arrow.triangle.branch",
                    description: Text("目录 \(response.name) 未初始化 Git，无法显示提交记录。")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let response {
                            repoStatusCard(response)
                        }

                        if filteredCommits.isEmpty {
                            ContentUnavailableView(
                                searchText.isEmpty ? "暂无提交记录" : "没有匹配的提交",
                                systemImage: searchText.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass",
                                description: Text(searchText.isEmpty ? "当前分支还没有任何 commit。" : "换个关键词、作者或哈希前缀试试。")
                            )
                            .padding(.vertical, 32)
                            .frame(maxWidth: .infinity)
                            .background(palette.card, in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                                    .stroke(palette.border, lineWidth: 0.8)
                            )
                        } else {
                            VStack(spacing: 0) {
                                ForEach(Array(filteredCommits.enumerated()), id: \.element.id) { idx, commit in
                                    NavigationLink {
                                        GitCommitDetailView(
                                            store: store,
                                            directoryPath: response?.repoRoot ?? directoryPath,
                                            commit: commit
                                        )
                                    } label: {
                                        commitRow(commit)
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 11)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if idx < filteredCommits.count - 1 {
                                        Divider()
                                            .overlay(palette.hairline)
                                            .padding(.leading, 36)
                                    }
                                }
                            }
                            .background(palette.card, in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                                    .stroke(palette.border, lineWidth: 0.8)
                            )
                            .shadow(color: palette.shadow, radius: 6, y: 2)

                            if hasMore && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button {
                                    Task { await loadMore() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if isLoadingMore {
                                            ProgressView().controlSize(.small)
                                        }
                                        Text(isLoadingMore ? "加载中…" : "加载更多提交")
                                            .font(.subheadline.weight(.medium))
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(palette.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .stroke(palette.border, lineWidth: 0.8)
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(isLoadingMore)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
                .refreshable {
                    await reload()
                }
            }
        }
        .background(palette.canvas.ignoresSafeArea())
        .searchable(text: $searchText, prompt: "搜索提交信息、哈希或作者…")
        .task(id: directoryPath) {
            await reload()
        }
    }

    private func repoStatusCard(_ info: GitLogResponse) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.caption.bold())
                    Text(info.branch ?? "HEAD")
                        .font(.caption.weight(.semibold).monospaced())
                        .lineLimit(1)
                }
                .foregroundStyle(palette.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(palette.accentSoft, in: Capsule())

                Spacer(minLength: 4)

                let isDirty = info.dirtyCount > 0
                HStack(spacing: 4) {
                    Circle()
                        .fill(isDirty ? Color.orange : Color.green)
                        .frame(width: 6, height: 6)
                    Text(isDirty ? "\(info.dirtyCount) 处未提交改动" : "工作区干净")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isDirty ? Color.orange : Color.green)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background((isDirty ? Color.orange : Color.green).opacity(palette.isDark ? 0.18 : 0.12), in: Capsule())
            }

            if let root = info.repoRoot, !root.isEmpty {
                Text(root)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(13)
        .background(palette.card, in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .shadow(color: palette.shadow, radius: 5, y: 2)
    }

    private func commitRow(_ commit: GitCommitSummary) -> some View {
        HStack(alignment: .top, spacing: 11) {
            VStack(spacing: 0) {
                Circle()
                    .fill(commit.refs.isEmpty ? palette.accent.opacity(0.65) : palette.accent)
                    .frame(width: 9, height: 9)
                    .padding(.top, 5)
            }
            .frame(width: 12)

            VStack(alignment: .leading, spacing: 5) {
                Text(commit.subject)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 6) {
                    Text(commit.shortHash)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(palette.accent)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 5, style: .continuous))

                    Text(commit.author)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Text(formatCommitRelativeDate(commit.date))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 2)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }

                if !commit.refs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(commit.refs.prefix(4), id: \.self) { ref in
                                let isHead = ref.contains("HEAD")
                                Text(ref)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(isHead ? .green : .secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (isHead ? Color.green : Color.secondary).opacity(palette.isDark ? 0.18 : 0.12),
                                        in: Capsule()
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

    private func reload() async {
        isLoading = true
        errorMessage = nil
        do {
            let res = try await store.fetchGitLog(path: directoryPath, limit: 30, skip: 0)
            response = res
            commits = res.commits
            hasMore = res.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard !isLoadingMore, hasMore else { return }
        isLoadingMore = true
        do {
            let res = try await store.fetchGitLog(path: directoryPath, limit: 30, skip: commits.count)
            let existing = Set(commits.map(\.hash))
            commits.append(contentsOf: res.commits.filter { !existing.contains($0.hash) })
            hasMore = res.hasMore
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingMore = false
    }
}

// MARK: - Git Commit Detail & Diff Viewer

struct GitCommitDetailView: View {
    @Bindable var store: ApprovalStore
    let directoryPath: String
    let commit: GitCommitSummary

    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.colorScheme) private var colorScheme

    @State private var detail: GitCommitDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var wrapDiff = true
    @State private var copiedHash = false

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, colorScheme: colorScheme)
    }

    var body: some View {
        Group {
            if isLoading && detail == nil {
                ProgressView("正在加载提交详情…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, detail == nil {
                ContentUnavailableView(
                    "无法加载提交详情",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
            } else if let detail {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        headerCard(detail)
                        changedFilesCard(detail)
                        if !detail.diff.isEmpty {
                            diffCard(detail)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
        }
        .background(palette.canvas.ignoresSafeArea())
        .navigationTitle(commit.shortHash)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    wrapDiff.toggle()
                } label: {
                    Image(systemName: wrapDiff ? "text.justify.left" : "arrow.left.and.right.text.vertical")
                }
                .accessibilityLabel(wrapDiff ? "关闭自动换行" : "开启自动换行")

                Button {
                    UIPasteboard.general.string = detail?.hash ?? commit.hash
                    copiedHash = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedHash = false
                    }
                } label: {
                    Image(systemName: copiedHash ? "checkmark" : "doc.on.doc")
                }
                .accessibilityLabel("复制提交哈希")
            }
        }
        .task(id: commit.hash) {
            isLoading = true
            errorMessage = nil
            do {
                detail = try await store.fetchGitCommitDetail(path: directoryPath, hash: commit.hash)
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }

    private func headerCard(_ d: GitCommitDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(d.subject)
                .font(.headline)
                .foregroundStyle(.primary)
                .textSelection(.enabled)

            if !d.body.isEmpty {
                Text(d.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Divider().overlay(palette.hairline)

            HStack(spacing: 8) {
                Label(d.author, systemImage: "person.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(formatCommitFullDate(d.date))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            Text(d.hash)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(14)
        .background(palette.card, in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
    }

    private func changedFilesCard(_ d: GitCommitDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("变更文件（\(d.files.count)）")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
                Spacer()
                HStack(spacing: 6) {
                    Text("+\(d.totalAdditions)")
                        .foregroundStyle(.green)
                    Text("-\(d.totalDeletions)")
                        .foregroundStyle(.red)
                }
                .font(.caption.bold().monospacedDigit())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.elevated)

            Divider().overlay(palette.hairline)

            ForEach(Array(d.files.enumerated()), id: \.element.id) { idx, file in
                HStack(spacing: 8) {
                    Image(systemName: "doc.text")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(file.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: 6)
                    if file.binary {
                        Text("BIN")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            if file.additions > 0 {
                                Text("+\(file.additions)")
                                    .foregroundStyle(.green)
                            }
                            if file.deletions > 0 {
                                Text("-\(file.deletions)")
                                    .foregroundStyle(.red)
                            }
                        }
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8.5)

                if idx < d.files.count - 1 {
                    Divider()
                        .overlay(palette.hairline)
                        .padding(.leading, 34)
                }
            }
        }
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
    }

    private func diffCard(_ d: GitCommitDetail) -> some View {
        let lines = d.diff.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("代码差异 (Diff)")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
                Spacer()
                if d.diffTruncated {
                    Text("已截断（超过 120 KB）")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(palette.elevated)

            Divider().overlay(palette.hairline)

            Group {
                if wrapDiff {
                    diffLinesStack(lines)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        diffLinesStack(lines)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
    }

    private func diffLinesStack(_ lines: [String]) -> some View {
        LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(diffTextColor(for: line))
                    .fixedSize(horizontal: !wrapDiff, vertical: true)
                    .frame(maxWidth: wrapDiff ? .infinity : nil, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 1)
                    .background(diffBackgroundColor(for: line))
            }
        }
        .textSelection(.enabled)
    }

    private func diffTextColor(for line: String) -> Color {
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff --git") {
            return .primary
        }
        if line.hasPrefix("+") {
            return palette.isDark ? Color(red: 0.45, green: 0.92, blue: 0.62) : Color(red: 0.08, green: 0.50, blue: 0.24)
        }
        if line.hasPrefix("-") {
            return palette.isDark ? Color(red: 1.0, green: 0.52, blue: 0.52) : Color(red: 0.72, green: 0.14, blue: 0.14)
        }
        if line.hasPrefix("@@") {
            return palette.accent
        }
        return .secondary
    }

    private func diffBackgroundColor(for line: String) -> Color {
        if line.hasPrefix("diff --git") {
            return palette.elevated
        }
        if line.hasPrefix("+") && !line.hasPrefix("+++") {
            return Color.green.opacity(palette.isDark ? 0.14 : 0.10)
        }
        if line.hasPrefix("-") && !line.hasPrefix("---") {
            return Color.red.opacity(palette.isDark ? 0.14 : 0.10)
        }
        if line.hasPrefix("@@") {
            return palette.accentSoft
        }
        return .clear
    }
}
