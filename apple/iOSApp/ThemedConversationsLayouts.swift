import SwiftUI
import AntigravityRemoteShared

// MARK: - Helpers

private let themedMonthDayDashFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd"
    return formatter
}()

private let themedMonthDaySlashFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM/dd"
    return formatter
}()

func compactTimeLabel(_ date: Date) -> String {
    let seconds = max(0, Int(Date().timeIntervalSince(date)))
    if seconds < 60 { return "刚刚" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)分钟前" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)小时前" }
    let days = hours / 24
    if days < 7 { return "\(days)天前" }
    return themedMonthDayDashFormatter.string(from: date)
}

func shortMonoTimeLabel(_ date: Date) -> String {
    let seconds = max(0, Int(Date().timeIntervalSince(date)))
    if seconds < 60 { return "now" }
    let minutes = seconds / 60
    if minutes < 60 { return "\(minutes)m" }
    let hours = minutes / 60
    if hours < 24 { return "\(hours)h" }
    let days = hours / 24
    if days < 30 { return "\(days)d" }
    return themedMonthDaySlashFormatter.string(from: date)
}

extension ConversationGroup {
    var primaryProjectPath: String? {
        guard id != ConversationGroup.recentID && id != ConversationGroup.otherID else { return nil }
        return conversations.compactMap(\.projectPath).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var latestUpdatedAt: Date? {
        conversations.first?.updatedAt
    }

    var collapsedSubtitle: String {
        if id == ConversationGroup.otherID { return "未归类项目对话" }
        if id == ConversationGroup.recentID { return "桌面最近对话" }
        var parts: [String] = []
        if hasRunning {
            let runningCount = conversations.filter { $0.runState == .running }.count
            parts.append("\(runningCount) 个运行中")
        }
        if let latest = latestUpdatedAt {
            parts.append("更新于 \(compactTimeLabel(latest))")
        }
        return parts.isEmpty ? "\(conversations.count) 个会话" : parts.joined(separator: " · ")
    }
}

// MARK: - Unified Top Telemetry & Service Status Strip

struct ThemedTopTelemetryBar: View {
    @Bindable var store: ApprovalStore
    let palette: ThemePalette
    let onOpenQuota: (QuotaProviderTab) -> Void
    @State private var statusExpanded = false

    private var agyPercent: Int? {
        let groups = (store.quotaUsage?.groups ?? []).filter { !$0.name.lowercased().contains("codex") }
        let gemini = groups.first(where: { $0.name.lowercased().contains("gemini") }) ?? groups.first
        return gemini?.buckets.first(where: { $0.window == "5h" })?.remainingPercent
            ?? gemini?.buckets.first?.remainingPercent
    }

    private var codexPercent: Int? {
        let group = (store.quotaUsage?.groups ?? []).first(where: { $0.name.lowercased().contains("codex") })
        return group?.buckets.first?.remainingPercent
    }

    private var hasUnavailableService: Bool {
        guard store.isEffectivelyConnected else { return true }
        return (store.agents.enabled.contains(.codex) && (!store.codexAvailable || store.codexDesktopAvailable == false))
            || (store.agents.enabled.contains(.claude) && !store.claudeAvailable)
            || (store.agents.enabled.contains(.deepseek) && !store.deepseekAvailable)
    }

    private var isConnected: Bool {
        store.isEffectivelyConnected
    }

    private var statusBadgeText: String {
        guard isConnected else { return "连接待确认" }
        if palette.theme == .ideTree {
            return hasUnavailableService ? "部分待确认" : "在线"
        }
        return hasUnavailableService ? "部分待确认" : "全部就绪"
    }

    private var statusBadgeColor: Color {
        guard isConnected else { return .orange }
        return hasUnavailableService ? .orange : (palette.isDark ? Color(red: 0.24, green: 0.85, blue: 0.56) : .green)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Quota metrics side (tapping opens QuotaDetailSheet)
                Button {
                    let tab: QuotaProviderTab = store.agents.enabled.contains(.antigravity) ? .antigravity : .codex
                    onOpenQuota(tab)
                } label: {
                    HStack(spacing: 12) {
                        if store.agents.enabled.contains(.antigravity) {
                            quotaMiniMetric(
                                label: "AGY",
                                percent: agyPercent,
                                tint: palette.accent,
                                isLoading: store.isLoadingQuota && store.quotaUsage == nil
                            )
                        }
                        if store.agents.enabled.contains(.codex) {
                            quotaMiniMetric(
                                label: "Codex",
                                percent: codexPercent,
                                tint: palette.isDark ? Color(red: 0.22, green: 0.85, blue: 0.65) : .mint,
                                isLoading: store.isLoadingQuota && store.quotaUsage == nil
                            )
                        }
                        if !store.agents.enabled.contains(.antigravity) && !store.agents.enabled.contains(.codex) {
                            Label("发送服务状态", systemImage: "antenna.radiowaves.left.and.right")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                // Service readiness toggle
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        statusExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        if palette.theme == .ideTree {
                            Text(statusBadgeText)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(statusBadgeColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(statusBadgeColor.opacity(0.14), in: Capsule())
                                .overlay(Capsule().stroke(statusBadgeColor.opacity(0.32), lineWidth: 0.7))
                        } else {
                            Text(statusBadgeText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(statusBadgeColor)
                            Image(systemName: statusExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(statusBadgeColor.opacity(0.8))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, palette.theme == .workspaceBento ? 9 : 10)

            if statusExpanded {
                Divider()
                    .overlay(palette.hairline)
                    .padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 7) {
                    if isConnected {
                        if store.agents.enabled.contains(.antigravity) {
                            serviceStatusRow("Antigravity", detail: "已连接电脑 · 桌面服务待验证", unavailable: false)
                        }
                        if store.agents.enabled.contains(.codex) {
                            serviceStatusRow(
                                "Codex",
                                detail: store.codexAvailable
                                    ? (store.codexDesktopAvailable == false ? "CLI 已识别 · 桌面未检测到" : (store.codexDesktopAvailable == true ? "CLI / 桌面已识别" : "CLI 已识别 · 桌面待验证"))
                                    : "尚未检测到 CLI",
                                unavailable: !store.codexAvailable || store.codexDesktopAvailable == false
                            )
                        }
                        if store.agents.enabled.contains(.deepseek) {
                            serviceStatusRow("DeepSeek", detail: store.deepseekAvailable ? "CLI 已识别" : "尚未检测到 CLI", unavailable: !store.deepseekAvailable)
                        }
                        if store.agents.enabled.contains(.claude) {
                            serviceStatusRow("Claude Code", detail: store.claudeAvailable ? "CLI 已识别" : "尚未检测到 CLI", unavailable: !store.claudeAvailable)
                        }
                        Text("检测仅供参考，不拦截发送；实际结果以发送响应为准。")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Label("实时连接未就绪 · 可尝试发送，失败保留草稿", systemImage: "wifi.slash")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            palette.theme == .workspaceBento ? palette.elevated : palette.card,
            in: RoundedRectangle(cornerRadius: palette.theme == .ideTree ? 11 : 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: palette.theme == .ideTree ? 11 : 14, style: .continuous)
                .stroke(hasUnavailableService ? Color.orange.opacity(0.32) : palette.border, lineWidth: 0.8)
        )
        .shadow(color: palette.theme == .workspaceBento ? .clear : palette.shadow, radius: 5, y: 2)
    }

    @ViewBuilder
    private func quotaMiniMetric(label: String, percent: Int?, tint: Color, isLoading: Bool) -> some View {
        let barTint: Color = {
            guard let p = percent else { return tint }
            if p <= 0 { return .red }
            if p < 20 { return .orange }
            return tint
        }()

        if palette.theme == .workspaceBento {
            HStack(spacing: 4) {
                Circle()
                    .fill(barTint)
                    .frame(width: 6, height: 6)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                if isLoading {
                    ProgressView().controlSize(.mini)
                } else if let p = percent {
                    Text(p <= 0 ? "0%" : "\(p)%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(p < 20 ? barTint : .primary)
                } else {
                    Text("--")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Text(label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    if isLoading {
                        ProgressView().controlSize(.mini)
                    } else if let p = percent {
                        Text(p <= 0 ? "用完" : "\(p)%")
                            .font(.system(size: 11.5, weight: .bold, design: palette.theme == .ideTree ? .monospaced : .default))
                            .monospacedDigit()
                            .foregroundStyle(p < 20 ? barTint : .primary)
                    } else {
                        Text("查看")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.tertiary)
                    }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                        Capsule()
                            .fill(barTint)
                            .frame(width: geo.size.width * CGFloat(max(0, min(100, percent ?? 0))) / 100.0)
                    }
                }
                .frame(width: 68, height: 4)
            }
        }
    }

    private func serviceStatusRow(_ name: String, detail: String, unavailable: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: unavailable ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(unavailable ? Color.orange : Color.green)
            Text(name)
                .font(.caption.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Text(detail)
                .font(.caption)
                .foregroundStyle(unavailable ? Color.orange : Color.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Themed Pending Action Banner

struct ThemedPendingActionBanner: View {
    let count: Int
    let palette: ThemePalette
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 9) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                Text("\(count) 项操作等待你的确认")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("去处理")
                    .font(.caption2.bold())
                    .foregroundStyle(.orange)
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(.orange)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(Color.orange.opacity(palette.isDark ? 0.16 : 0.12), in: RoundedRectangle(cornerRadius: palette.theme == .ideTree ? 10 : 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: palette.theme == .ideTree ? 10 : 14, style: .continuous)
                    .stroke(Color.orange.opacity(0.38), lineWidth: 0.85)
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Themed Provider Filter Bar

struct ThemedProviderFilterOption: Identifiable, Hashable {
    let id: String
    let label: String
}

struct ThemedProviderFilterBar: View {
    let options: [ThemedProviderFilterOption]
    @Binding var selectedId: String
    let palette: ThemePalette

    var body: some View {
        switch palette.theme {
        case .modularCards:
            HStack(spacing: 3) {
                ForEach(options) { option in
                    let isSelected = selectedId == option.id
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedId = option.id
                        }
                    } label: {
                        Text(option.label)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? .primary : .secondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(
                                isSelected ? palette.card : Color.clear,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                            .shadow(color: isSelected ? palette.shadow : .clear, radius: 3, y: 1)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.6)
            )

        case .workspaceBento:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(options) { option in
                        let isSelected = selectedId == option.id
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedId = option.id
                            }
                        } label: {
                            Text(option.label)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? (palette.isDark ? Color.black : Color.white) : .secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6.5)
                                .background(
                                    isSelected
                                        ? (palette.isDark ? Color.white : Color(red: 0.14, green: 0.14, blue: 0.16))
                                        : palette.elevated,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

        case .ideTree:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(options) { option in
                        let isSelected = selectedId == option.id
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                selectedId = option.id
                            }
                        } label: {
                            Text(option.label)
                                .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? Color.white : .secondary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? palette.accent : palette.card,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(isSelected ? palette.accent.opacity(0.6) : palette.border, lineWidth: 0.8)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - Theme 1: Modular Folder Cards

struct ModularFolderCardView<RowContent: View>: View {
    let group: ConversationGroup
    let isCollapsed: Bool
    let palette: ThemePalette
    let onToggle: () -> Void
    let onNewInFolder: ((String) -> Void)?
    var onOpenGit: ((String) -> Void)? = nil
    var onDeleteFolder: ((ConversationGroup) -> Void)? = nil
    @ViewBuilder let rowBuilder: (ConversationSummary) -> RowContent

    private var accent: Color { palette.folderAccent(for: group.id) }

    var body: some View {
        VStack(spacing: 0) {
            // Card Header
            HStack(spacing: 0) {
                Button(action: onToggle) {
                    HStack(spacing: 11) {
                        ZStack(alignment: .bottomTrailing) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(accent.opacity(palette.isDark ? 0.20 : 0.14))
                                    .frame(width: 34, height: 34)
                                Image(systemName: palette.folderSymbol(for: group.id))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(accent)
                            }
                            if isCollapsed && group.hasRunning {
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 8, height: 8)
                                    .overlay(Circle().stroke(palette.card, lineWidth: 1.5))
                                    .offset(x: 2, y: 2)
                            }
                        }

                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(group.name)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            if isCollapsed {
                                Text(group.collapsedSubtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                HStack(spacing: 6) {
                                    Text("\(group.conversations.count)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 1.5)
                                        .background(palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06), in: Capsule())

                                    if group.hasRunning {
                                        HStack(spacing: 3.5) {
                                            Circle()
                                                .fill(Color.blue)
                                                .frame(width: 5.5, height: 5.5)
                                            Text("运行中")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .foregroundStyle(.blue)
                                        }
                                        .padding(.horizontal, 6.5)
                                        .padding(.vertical, 1.5)
                                        .background(Color.blue.opacity(palette.isDark ? 0.20 : 0.12), in: Capsule())
                                    }

                                    if group.pendingApprovalCount > 0 {
                                        Text("\(group.pendingApprovalCount) 待审")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(.orange)
                                            .padding(.horizontal, 6.5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.orange.opacity(palette.isDark ? 0.22 : 0.15), in: Capsule())
                                    }
                                }
                            }
                        }

                        Spacer(minLength: 4)

                        if isCollapsed {
                            if group.hasRunning {
                                HStack(spacing: 3.5) {
                                    Circle()
                                        .fill(Color.blue)
                                        .frame(width: 5.5, height: 5.5)
                                    Text("运行中")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.blue)
                                }
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 2)
                                .background(Color.blue.opacity(palette.isDark ? 0.20 : 0.12), in: Capsule())
                            }
                            if group.pendingApprovalCount > 0 {
                                Text("\(group.pendingApprovalCount) 待审")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.orange)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                            }
                            Text("\(group.conversations.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(palette.isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.055), in: Capsule())

                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 22, height: 28)
                        }
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, isCollapsed ? 14 : 6)
                    .padding(.vertical, isCollapsed ? 12 : 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isCollapsed {
                    if let path = group.primaryProjectPath, let onNewInFolder {
                        Button {
                            onNewInFolder(path)
                        } label: {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                                .frame(width: 34, height: 36)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("在 \(group.name) 中新建会话")
                    }

                    Button(action: onToggle) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 28, height: 36)
                            .padding(.trailing, 10)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(isCollapsed ? palette.card : palette.elevated)
            .contextMenu {
                if let path = group.primaryProjectPath {
                    if let onOpenGit {
                        Button {
                            onOpenGit(path)
                        } label: {
                            Label("查看 Git 提交记录", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    if let onNewInFolder {
                        Button {
                            onNewInFolder(path)
                        } label: {
                            Label("在此文件夹新建会话", systemImage: "plus.bubble")
                        }
                    }
                }
                if let onDeleteFolder, !group.conversations.isEmpty {
                    Divider()
                    Button(role: .destructive) {
                        onDeleteFolder(group)
                    } label: {
                        Label("删除文件夹内所有会话…", systemImage: "trash")
                    }
                }
            }

            // Expanded Rows
            if !isCollapsed {
                Divider().overlay(palette.hairline)

                VStack(spacing: 0) {
                    ForEach(Array(group.conversations.enumerated()), id: \.element.id) { idx, conv in
                        rowBuilder(conv)
                        if idx < group.conversations.count - 1 {
                            Divider()
                                .overlay(palette.hairline)
                                .padding(.leading, 59)
                        }
                    }
                }
                .background(palette.card)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .shadow(color: palette.shadow, radius: 7, y: 2)
    }
}

// MARK: - Theme 2: Workspace Bento Folder Grid

struct WorkspaceBentoFolderGrid: View {
    let groups: [ConversationGroup]
    @Binding var selectedGroupId: String?
    @Binding var showAllFolders: Bool
    let palette: ThemePalette
    let onNewInFolder: (String) -> Void
    let onOpenFiles: (String) -> Void
    var onOpenGit: ((String) -> Void)? = nil
    var onDeleteFolder: ((ConversationGroup) -> Void)? = nil

    private var visibleGroups: [ConversationGroup] {
        showAllFolders ? groups : Array(groups.prefix(4))
    }

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("项目文件夹")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                Spacer()
                if selectedGroupId != nil {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedGroupId = nil
                        }
                    } label: {
                        Text("显示全部")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(palette.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                if groups.count > 4 {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            showAllFolders.toggle()
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(showAllFolders ? "收起" : "全部 \(groups.count)")
                            Image(systemName: showAllFolders ? "chevron.up" : "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                }
            }

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(visibleGroups) { group in
                    bentoCard(for: group)
                }
            }
        }
    }

    private func bentoCard(for group: ConversationGroup) -> some View {
        let isSelected = selectedGroupId == group.id
        let accent = palette.folderAccent(for: group.id)

        return Button {
            withAnimation(.snappy(duration: 0.2)) {
                selectedGroupId = isSelected ? nil : group.id
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Tactile folder top-tab accent strip
                HStack {
                    Capsule()
                        .fill(accent.opacity(isSelected ? 0.95 : 0.7))
                        .frame(width: 40, height: 3.5)
                    Spacer()
                }
                .padding(.bottom, 10)

                HStack(alignment: .top) {
                    Image(systemName: palette.folderSymbol(for: group.id))
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(accent)
                    Spacer()
                    if group.hasRunning {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 5, height: 5)
                            Text("运行中")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.blue)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(palette.isDark ? 0.20 : 0.12), in: Capsule())
                    }
                }
                .padding(.bottom, 8)

                Text(group.name)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.bottom, 4)

                HStack(spacing: 4) {
                    Text("\(group.conversations.count) 会话")
                        .foregroundStyle(.secondary)
                    if group.pendingApprovalCount > 0 {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text("\(group.pendingApprovalCount) 待审")
                            .fontWeight(.semibold)
                            .foregroundStyle(.orange)
                    } else if let latest = group.latestUpdatedAt {
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(compactTimeLabel(latest))
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.system(size: 11))
                .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.top, 0)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? palette.accentSoft : palette.card,
                in: RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: palette.cardRadius, style: .continuous)
                    .stroke(isSelected ? palette.accent : palette.border, lineWidth: isSelected ? 1.5 : 0.8)
            )
            .shadow(color: palette.shadow, radius: isSelected ? 8 : 5, y: 2)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let path = group.primaryProjectPath {
                Button {
                    onNewInFolder(path)
                } label: {
                    Label("在此文件夹新建会话", systemImage: "plus.bubble")
                }
                Button {
                    onOpenFiles(path)
                } label: {
                    Label("查看项目文件", systemImage: "doc.text.magnifyingglass")
                }
                if let onOpenGit {
                    Button {
                        onOpenGit(path)
                    } label: {
                        Label("查看 Git 提交记录", systemImage: "clock.arrow.circlepath")
                    }
                }
            }
            Button {
                selectedGroupId = isSelected ? nil : group.id
            } label: {
                Label(isSelected ? "取消筛选" : "仅查看此项目会话", systemImage: "line.3.horizontal.decrease.circle")
            }
            if let onDeleteFolder, !group.conversations.isEmpty {
                Divider()
                Button(role: .destructive) {
                    onDeleteFolder(group)
                } label: {
                    Label("删除文件夹内所有会话…", systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Theme 3: Dark/Precision IDE Tree Folder Group

struct IDETreeFolderGroupView<RowContent: View>: View {
    let group: ConversationGroup
    let isCollapsed: Bool
    let palette: ThemePalette
    let onToggle: () -> Void
    let onNewInFolder: ((String) -> Void)?
    var onOpenGit: ((String) -> Void)? = nil
    var onDeleteFolder: ((ConversationGroup) -> Void)? = nil
    @ViewBuilder let rowBuilder: (ConversationSummary) -> RowContent

    private var accent: Color { palette.folderAccent(for: group.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Precision IDE Folder Bar
            HStack(spacing: 0) {
                Button(action: onToggle) {
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(accent)
                            .frame(width: 3, height: 20)

                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)

                        Image(systemName: palette.folderSymbol(for: group.id))
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(accent)

                        Text(group.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text("[\(group.conversations.count)]")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(palette.isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.05), in: RoundedRectangle(cornerRadius: 5))

                        if group.hasRunning {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(Color.cyan)
                                    .frame(width: 5.5, height: 5.5)
                                Text("运行中")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.cyan)
                            }
                        } else if group.pendingApprovalCount > 0 {
                            Text("\(group.pendingApprovalCount) 待审")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 1.5)
                                .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 5))
                        }

                        Spacer(minLength: 4)

                        if (isCollapsed || group.primaryProjectPath == nil || onNewInFolder == nil),
                           let latest = group.latestUpdatedAt {
                            Text(shortMonoTimeLabel(latest))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, (!isCollapsed && group.primaryProjectPath != nil && onNewInFolder != nil) ? 4 : 11)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !isCollapsed, let path = group.primaryProjectPath, let onNewInFolder {
                    Button {
                        onNewInFolder(path)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 36)
                            .padding(.trailing, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("在 \(group.name) 中新建会话")
                }
            }
            .background(palette.elevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(palette.border, lineWidth: 0.85)
            )
            .contextMenu {
                if let path = group.primaryProjectPath {
                    if let onOpenGit {
                        Button {
                            onOpenGit(path)
                        } label: {
                            Label("查看 Git 提交记录", systemImage: "clock.arrow.circlepath")
                        }
                    }
                    if let onNewInFolder {
                        Button {
                            onNewInFolder(path)
                        } label: {
                            Label("在此文件夹新建会话", systemImage: "plus.bubble")
                        }
                    }
                }
                if let onDeleteFolder, !group.conversations.isEmpty {
                    Divider()
                    Button(role: .destructive) {
                        onDeleteFolder(group)
                    } label: {
                        Label("删除文件夹内所有会话…", systemImage: "trash")
                    }
                }
            }

            // Indented Tree Children with Vertical Guide Line
            if !isCollapsed {
                HStack(alignment: .top, spacing: 0) {
                    // Continuous Vertical Guide Line
                    Rectangle()
                        .fill(palette.treeGuide)
                        .frame(width: 1.5)
                        .padding(.leading, 14)
                        .padding(.trailing, 11)
                        .padding(.vertical, 4)

                    VStack(spacing: 8) {
                        ForEach(group.conversations) { conv in
                            let hasPending = conv.pendingApprovalCount > 0
                            rowBuilder(conv)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(
                                            hasPending ? Color.orange.opacity(0.45) : palette.border,
                                            lineWidth: hasPending ? 1.0 : 0.75
                                        )
                                )
                        }
                    }
                }
            }
        }
    }
}
