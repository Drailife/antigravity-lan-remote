import SwiftUI
import AntigravityRemoteShared

// MARK: - Appearance Mode (System / Light / Dark)

enum AppAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "暗黑"
        }
    }

    var icon: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.stars.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

// MARK: - 3 Selectable UI Themes

enum AppUITheme: String, CaseIterable, Identifiable, Sendable {
    case modularCards
    case workspaceBento
    case ideTree

    var id: String { rawValue }

    var title: String {
        switch self {
        case .modularCards: "分层卡片"
        case .workspaceBento: "工作区 Bento"
        case .ideTree: "极客树状"
        }
    }

    var shortLabel: String {
        switch self {
        case .modularCards: "卡片"
        case .workspaceBento: "网格"
        case .ideTree: "树状"
        }
    }

    var subtitle: String {
        switch self {
        case .modularCards: "圆角文件夹容器卡，展开折叠利落规整"
        case .workspaceBento: "双列项目文件夹网格 + 聚焦会话流"
        case .ideTree: "IDE 文件树导轨与高密度控制台"
        }
    }

    var icon: String {
        switch self {
        case .modularCards: "rectangle.stack.fill"
        case .workspaceBento: "square.grid.2x2.fill"
        case .ideTree: "list.bullet.indent"
        }
    }
}

// MARK: - Theme Palette (Light & Night-Friendly Dark Mode)

struct ThemePalette: Sendable {
    let theme: AppUITheme
    let isDark: Bool

    let canvas: Color
    let card: Color
    let elevated: Color
    let hairline: Color
    let border: Color
    let accent: Color
    let accentSoft: Color
    let userBubbleStart: Color
    let userBubbleEnd: Color
    let treeGuide: Color
    let shadow: Color
    let cardRadius: CGFloat
    let rowRadius: CGFloat

    static func resolve(theme: AppUITheme, colorScheme: ColorScheme) -> ThemePalette {
        let isDark = colorScheme == .dark
        switch theme {
        case .modularCards:
            return ThemePalette(
                theme: theme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.055, green: 0.063, blue: 0.082) : Color(red: 0.953, green: 0.961, blue: 0.976),
                card: isDark ? Color(red: 0.102, green: 0.114, blue: 0.145) : Color.white,
                elevated: isDark ? Color(red: 0.133, green: 0.149, blue: 0.192) : Color(red: 0.969, green: 0.973, blue: 0.988),
                hairline: isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.065),
                border: isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06),
                accent: isDark ? Color(red: 0.48, green: 0.49, blue: 1.0) : Color(red: 0.345, green: 0.337, blue: 0.839),
                accentSoft: isDark ? Color(red: 0.48, green: 0.49, blue: 1.0).opacity(0.18) : Color(red: 0.345, green: 0.337, blue: 0.839).opacity(0.12),
                userBubbleStart: isDark ? Color(red: 0.36, green: 0.38, blue: 0.92) : Color(red: 0.345, green: 0.337, blue: 0.839),
                userBubbleEnd: isDark ? Color(red: 0.24, green: 0.46, blue: 0.94) : Color(red: 0.19, green: 0.48, blue: 0.96),
                treeGuide: isDark ? Color.white.opacity(0.14) : Color.indigo.opacity(0.2),
                shadow: isDark ? Color.black.opacity(0.32) : Color.black.opacity(0.045),
                cardRadius: 18,
                rowRadius: 14
            )

        case .workspaceBento:
            return ThemePalette(
                theme: theme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.067, green: 0.071, blue: 0.086) : Color(red: 0.969, green: 0.965, blue: 0.949),
                card: isDark ? Color(red: 0.114, green: 0.122, blue: 0.149) : Color.white,
                elevated: isDark ? Color(red: 0.153, green: 0.161, blue: 0.196) : Color(red: 0.945, green: 0.941, blue: 0.922),
                hairline: isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.06),
                border: isDark ? Color.white.opacity(0.09) : Color(red: 0.15, green: 0.13, blue: 0.10).opacity(0.08),
                accent: isDark ? Color(red: 0.50, green: 0.51, blue: 1.0) : Color(red: 0.333, green: 0.322, blue: 0.851),
                accentSoft: isDark ? Color(red: 0.50, green: 0.51, blue: 1.0).opacity(0.18) : Color(red: 0.333, green: 0.322, blue: 0.851).opacity(0.11),
                userBubbleStart: isDark ? Color(red: 0.35, green: 0.36, blue: 0.88) : Color(red: 0.333, green: 0.322, blue: 0.851),
                userBubbleEnd: isDark ? Color(red: 0.25, green: 0.44, blue: 0.86) : Color(red: 0.25, green: 0.43, blue: 0.92),
                treeGuide: isDark ? Color.white.opacity(0.14) : Color.indigo.opacity(0.2),
                shadow: isDark ? Color.black.opacity(0.30) : Color(red: 0.16, green: 0.14, blue: 0.10).opacity(0.055),
                cardRadius: 16,
                rowRadius: 15
            )

        case .ideTree:
            return ThemePalette(
                theme: theme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.051, green: 0.059, blue: 0.078) : Color(red: 0.941, green: 0.953, blue: 0.973),
                card: isDark ? Color(red: 0.086, green: 0.098, blue: 0.133) : Color.white,
                elevated: isDark ? Color(red: 0.114, green: 0.129, blue: 0.176) : Color(red: 0.914, green: 0.929, blue: 0.961),
                hairline: isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.07),
                border: isDark ? Color.white.opacity(0.10) : Color(red: 0.12, green: 0.16, blue: 0.26).opacity(0.10),
                accent: isDark ? Color(red: 0.431, green: 0.447, blue: 1.0) : Color(red: 0.357, green: 0.369, blue: 0.957),
                accentSoft: isDark ? Color(red: 0.431, green: 0.447, blue: 1.0).opacity(0.20) : Color(red: 0.357, green: 0.369, blue: 0.957).opacity(0.13),
                userBubbleStart: isDark ? Color(red: 0.35, green: 0.37, blue: 0.95) : Color(red: 0.357, green: 0.369, blue: 0.957),
                userBubbleEnd: isDark ? Color(red: 0.22, green: 0.46, blue: 0.96) : Color(red: 0.22, green: 0.45, blue: 0.96),
                treeGuide: isDark ? Color(red: 0.21, green: 0.25, blue: 0.36) : Color(red: 0.357, green: 0.369, blue: 0.957).opacity(0.28),
                shadow: isDark ? Color.black.opacity(0.36) : Color.black.opacity(0.04),
                cardRadius: 12,
                rowRadius: 12
            )
        }
    }

    func folderAccent(for groupId: String) -> Color {
        if groupId == ConversationGroup.recentID {
            return isDark ? Color(red: 0.45, green: 0.65, blue: 1.0) : .blue
        }
        if groupId == ConversationGroup.otherID {
            return .secondary
        }
        let swatches: [Color] = isDark
            ? [
                Color(red: 0.48, green: 0.50, blue: 1.0),
                Color(red: 0.22, green: 0.84, blue: 0.67),
                Color(red: 0.98, green: 0.69, blue: 0.25),
                Color(red: 0.35, green: 0.72, blue: 1.0),
                Color(red: 0.76, green: 0.52, blue: 1.0),
                Color(red: 0.96, green: 0.46, blue: 0.62)
            ]
            : [
                Color(red: 0.34, green: 0.35, blue: 0.86),
                Color(red: 0.08, green: 0.68, blue: 0.55),
                Color(red: 0.92, green: 0.56, blue: 0.12),
                Color(red: 0.16, green: 0.54, blue: 0.95),
                Color(red: 0.58, green: 0.34, blue: 0.88),
                Color(red: 0.86, green: 0.30, blue: 0.48)
            ]
        var hash: UInt64 = 5381
        for byte in groupId.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return swatches[Int(hash % UInt64(swatches.count))]
    }

    func folderSymbol(for groupId: String) -> String {
        if groupId == ConversationGroup.recentID { return "clock.fill" }
        if groupId == ConversationGroup.otherID { return "tray.fill" }
        return theme == .ideTree ? "folder" : "folder.fill"
    }
}

// MARK: - SwiftUI Environment Keys

private struct AppUIThemeKey: EnvironmentKey {
    static let defaultValue: AppUITheme = .modularCards
}

private struct AppAppearanceModeKey: EnvironmentKey {
    static let defaultValue: AppAppearanceMode = .system
}

extension EnvironmentValues {
    var appUITheme: AppUITheme {
        get { self[AppUIThemeKey.self] }
        set { self[AppUIThemeKey.self] = newValue }
    }

    var appAppearanceMode: AppAppearanceMode {
        get { self[AppAppearanceModeKey.self] }
        set { self[AppAppearanceModeKey.self] = newValue }
    }
}

// MARK: - Theme Storage Keys

enum ThemeStorageKeys {
    static let uiTheme = "appUITheme"
    static let appearanceMode = "appAppearanceMode"
    static let userBubbleStyle = "chatUserBubbleStyle"
    static let assistantBubbleStyle = "chatAssistantBubbleStyle"
}

// MARK: - Theme Preview Mini-Card (for Settings)

struct ThemePreviewOptionCard: View {
    let theme: AppUITheme
    let isSelected: Bool
    let previewScheme: ColorScheme
    let onSelect: () -> Void

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: theme, colorScheme: previewScheme)
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 7) {
                miniScreenPreview
                    .frame(height: 92)
                    .frame(maxWidth: .infinity)
                    .background(palette.canvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(
                                isSelected ? palette.accent : palette.border,
                                lineWidth: isSelected ? 2 : 0.8
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 4) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(palette.accent)
                    }
                    Text(theme.title)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.title)主题，\(theme.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private var miniScreenPreview: some View {
        switch theme {
        case .modularCards:
            VStack(spacing: 5) {
                // Unified folder card
                VStack(spacing: 0) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(palette.accent)
                            .frame(width: 10, height: 10)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(previewScheme == .dark ? Color.white.opacity(0.75) : Color.black.opacity(0.65))
                            .frame(width: 34, height: 4)
                        Spacer()
                        Circle()
                            .fill(palette.accent.opacity(0.35))
                            .frame(width: 6, height: 6)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background(palette.elevated)

                    VStack(spacing: 4) {
                        miniRow(dot: .blue, width: 40)
                        miniRow(dot: .orange, width: 32)
                    }
                    .padding(6)
                }
                .background(palette.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 0.6))

                // Collapsed folder card
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.mint)
                        .frame(width: 10, height: 10)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(previewScheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.45))
                        .frame(width: 30, height: 4)
                    Spacer()
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(palette.border, lineWidth: 0.6))
            }
            .padding(7)

        case .workspaceBento:
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    miniBentoCell(color: palette.accent, active: true)
                    miniBentoCell(color: .mint, active: false)
                }
                VStack(spacing: 4) {
                    miniRow(dot: palette.accent, width: 42)
                    miniRow(dot: .orange, width: 34)
                }
                .padding(6)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(palette.border, lineWidth: 0.6))
            }
            .padding(7)

        case .ideTree:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.accent)
                        .frame(width: 2.5, height: 10)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(previewScheme == .dark ? Color.white.opacity(0.8) : Color.black.opacity(0.7))
                        .frame(width: 38, height: 4)
                    Spacer()
                    RoundedRectangle(cornerRadius: 2)
                        .fill(palette.accent.opacity(0.35))
                        .frame(width: 10, height: 5)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 4)
                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 6))

                HStack(spacing: 5) {
                    Rectangle()
                        .fill(palette.treeGuide)
                        .frame(width: 1.5)
                        .padding(.leading, 6)
                    VStack(spacing: 4) {
                        miniRow(dot: .cyan, width: 34)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4)
                            .background(palette.card, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(palette.border, lineWidth: 0.5))
                        miniRow(dot: .orange, width: 28)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4)
                            .background(palette.card, in: RoundedRectangle(cornerRadius: 5))
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.orange.opacity(0.4), lineWidth: 0.6))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(7)
        }
    }

    private func miniRow(dot: Color, width: CGFloat) -> some View {
        HStack(spacing: 4) {
            Circle().fill(dot).frame(width: 5, height: 5)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(previewScheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.45))
                .frame(width: width, height: 3.5)
            Spacer(minLength: 0)
        }
    }

    private func miniBentoCell(color: Color, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(color)
                .frame(width: 11, height: 8)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(previewScheme == .dark ? Color.white.opacity(0.65) : Color.black.opacity(0.55))
                .frame(width: 26, height: 3.5)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(
            active ? palette.accentSoft : palette.card,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(active ? palette.accent : palette.border, lineWidth: active ? 1.2 : 0.6)
        )
    }
}

// MARK: - Slim Wide Floating Liquid Glass Bottom Tab Bar

struct SlimFloatingTabBar: View {
    @Binding var selectedTab: Int
    let pendingCount: Int
    let palette: ThemePalette
    @Namespace private var activeTabNamespace

    private struct TabItem {
        let tag: Int
        let title: String
        let icon: String
        let activeIcon: String
    }

    private let items: [TabItem] = [
        TabItem(tag: 0, title: "会话", icon: "bubble.left.and.bubble.right", activeIcon: "bubble.left.and.bubble.right.fill"),
        TabItem(tag: 1, title: "待处理", icon: "checkmark.shield", activeIcon: "checkmark.shield.fill"),
        TabItem(tag: 2, title: "设置", icon: "gearshape", activeIcon: "gearshape.fill")
    ]

    var body: some View {
        let barContent = HStack(spacing: 4) {
            ForEach(items, id: \.tag) { item in
                let isSelected = selectedTab == item.tag
                Button {
                    guard selectedTab != item.tag else { return }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        selectedTab = item.tag
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isSelected ? item.activeIcon : item.icon)
                            .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                        Text(item.title)
                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if item.tag == 1 && pendingCount > 0 {
                            Text(pendingCount > 99 ? "99+" : "\(pendingCount)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.red, in: Capsule())
                        }
                    }
                    .foregroundStyle(isSelected ? palette.accent : (palette.isDark ? Color.white.opacity(0.72) : Color.primary.opacity(0.65)))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8.5)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(palette.accent.opacity(palette.isDark ? 0.26 : 0.14))
                                .overlay(
                                    Capsule()
                                        .stroke(palette.accent.opacity(palette.isDark ? 0.35 : 0.22), lineWidth: 0.7)
                                )
                                .matchedGeometryEffect(id: "slimActiveTab", in: activeTabNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)

        Group {
            if #available(iOS 26.0, *) {
                barContent
                    .glassEffect(.regular.interactive(), in: .capsule)
            } else {
                barContent
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(palette.isDark ? 0.24 : 0.65),
                                        Color.white.opacity(palette.isDark ? 0.06 : 0.12)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.9
                            )
                    )
                    .shadow(color: Color.black.opacity(palette.isDark ? 0.42 : 0.12), radius: 14, y: 5)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }
}
