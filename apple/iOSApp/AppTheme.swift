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

// MARK: - 8 Global Visual Atmosphere Themes

enum ThemeAmbientEffect: String, Sendable {
    case none
    case snow
    case sparkle
    case sakura
    case galaxy
    case pixel
    case rain
}

enum AppVisualTheme: String, CaseIterable, Identifiable, Sendable {
    case classic
    case winterFrost
    case animeSky
    case sakuraBreeze
    case starryGalaxy
    case pixelRetro
    case cyberNeon
    case matchaCozy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "默认简约"
        case .winterFrost: "冬日初雪"
        case .animeSky: "晴空物语"
        case .sakuraBreeze: "樱落和风"
        case .starryGalaxy: "璀璨星河"
        case .pixelRetro: "像素物语"
        case .cyberNeon: "霓虹夜雨"
        case .matchaCozy: "森系茶歇"
        }
    }

    var emoji: String {
        switch self {
        case .classic: "✨"
        case .winterFrost: "❄️"
        case .animeSky: "🌤️"
        case .sakuraBreeze: "🌸"
        case .starryGalaxy: "🌌"
        case .pixelRetro: "👾"
        case .cyberNeon: "⚡"
        case .matchaCozy: "🍵"
        }
    }

    var subtitle: String {
        switch self {
        case .classic: "纯净原生配色，清爽专注"
        case .winterFrost: "冰川蓝与雪松银，柔雪轻落"
        case .animeSky: "新海诚系青空云海与暖霞"
        case .sakuraBreeze: "绯樱粉与和纸白，花瓣微拂"
        case .starryGalaxy: "深空靛紫星云与细碎繁星"
        case .pixelRetro: "16-bit 复古暮空与像素描边"
        case .cyberNeon: "暗夜电光青与洋红微雨"
        case .matchaCozy: "暖米纸张与抹茶绿，久看不累"
        }
    }

    var ambientEffect: ThemeAmbientEffect {
        switch self {
        case .classic, .matchaCozy: .none
        case .winterFrost: .snow
        case .animeSky: .sparkle
        case .sakuraBreeze: .sakura
        case .starryGalaxy: .galaxy
        case .pixelRetro: .pixel
        case .cyberNeon: .rain
        }
    }

    var bundledWallpaperAsset: String? {
        switch self {
        case .winterFrost: "ThemeBgWinter"
        case .animeSky: "ThemeBgAnimeSky"
        case .sakuraBreeze: "ThemeBgSakura"
        case .cyberNeon: "ThemeBgCyberNeon"
        default: nil
        }
    }

    var hasProceduralScene: Bool {
        self == .starryGalaxy || self == .pixelRetro
    }

    var swatchColors: [Color] {
        switch self {
        case .classic: [Color(red: 0.35, green: 0.35, blue: 0.88), Color(red: 0.62, green: 0.68, blue: 0.96)]
        case .winterFrost: [Color(red: 0.17, green: 0.49, blue: 0.91), Color(red: 0.78, green: 0.90, blue: 1.0)]
        case .animeSky: [Color(red: 0.05, green: 0.65, blue: 0.91), Color(red: 0.98, green: 0.57, blue: 0.24)]
        case .sakuraBreeze: [Color(red: 0.88, green: 0.32, blue: 0.53), Color(red: 0.99, green: 0.85, blue: 0.90)]
        case .starryGalaxy: [Color(red: 0.49, green: 0.23, blue: 0.93), Color(red: 0.22, green: 0.91, blue: 0.83)]
        case .pixelRetro: [Color(red: 0.36, green: 0.36, blue: 0.90), Color(red: 1.0, green: 0.65, blue: 0.50)]
        case .cyberNeon: [Color(red: 0.06, green: 0.83, blue: 0.93), Color(red: 0.98, green: 0.24, blue: 0.56)]
        case .matchaCozy: [Color(red: 0.30, green: 0.49, blue: 0.31), Color(red: 0.91, green: 0.87, blue: 0.78)]
        }
    }
}

// MARK: - Theme Palette (Light & Night-Friendly Dark Mode)

struct ThemePalette: Sendable {
    let theme: AppUITheme
    let visualTheme: AppVisualTheme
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
    let headerGlow: Color
    let gradientTop: Color
    let gradientMid: Color
    let gradientBottom: Color
    let patternTint: Color
    let isPixelStyle: Bool

    static func resolve(
        theme: AppUITheme,
        visualTheme: AppVisualTheme = .classic,
        colorScheme: ColorScheme
    ) -> ThemePalette {
        let isDark = colorScheme == .dark
        let baseCardRadius: CGFloat = switch theme {
        case .modularCards: 18
        case .workspaceBento: 16
        case .ideTree: 12
        }
        let baseRowRadius: CGFloat = switch theme {
        case .modularCards: 14
        case .workspaceBento: 15
        case .ideTree: 12
        }

        switch visualTheme {
        case .classic:
            return resolveClassic(theme: theme, isDark: isDark)

        case .winterFrost:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.043, green: 0.075, blue: 0.125) : Color(red: 0.933, green: 0.961, blue: 0.988),
                card: isDark ? Color(red: 0.078, green: 0.122, blue: 0.192).opacity(0.92) : Color.white.opacity(0.92),
                elevated: isDark ? Color(red: 0.106, green: 0.165, blue: 0.255).opacity(0.92) : Color(red: 0.910, green: 0.953, blue: 0.992),
                hairline: isDark ? Color(red: 0.58, green: 0.79, blue: 1.0).opacity(0.11) : Color(red: 0.28, green: 0.53, blue: 0.78).opacity(0.12),
                border: isDark ? Color(red: 0.58, green: 0.79, blue: 1.0).opacity(0.18) : Color(red: 0.28, green: 0.53, blue: 0.78).opacity(0.18),
                accent: isDark ? Color(red: 0.41, green: 0.71, blue: 1.0) : Color(red: 0.17, green: 0.49, blue: 0.91),
                accentSoft: isDark ? Color(red: 0.41, green: 0.71, blue: 1.0).opacity(0.20) : Color(red: 0.17, green: 0.49, blue: 0.91).opacity(0.13),
                userBubbleStart: isDark ? Color(red: 0.17, green: 0.44, blue: 0.84) : Color(red: 0.18, green: 0.51, blue: 0.93),
                userBubbleEnd: isDark ? Color(red: 0.27, green: 0.57, blue: 0.92) : Color(red: 0.35, green: 0.65, blue: 0.97),
                treeGuide: isDark ? Color(red: 0.41, green: 0.71, blue: 1.0).opacity(0.24) : Color(red: 0.17, green: 0.49, blue: 0.91).opacity(0.24),
                shadow: isDark ? Color.black.opacity(0.36) : Color(red: 0.13, green: 0.29, blue: 0.49).opacity(0.07),
                cardRadius: baseCardRadius,
                rowRadius: baseRowRadius,
                headerGlow: isDark ? Color(red: 0.40, green: 0.70, blue: 1.0).opacity(0.26) : Color(red: 0.47, green: 0.75, blue: 1.0).opacity(0.32),
                gradientTop: isDark ? Color(red: 0.043, green: 0.086, blue: 0.161) : Color(red: 0.863, green: 0.933, blue: 1.0),
                gradientMid: isDark ? Color(red: 0.067, green: 0.133, blue: 0.231) : Color(red: 0.933, green: 0.965, blue: 1.0),
                gradientBottom: isDark ? Color(red: 0.102, green: 0.161, blue: 0.267) : Color(red: 0.894, green: 0.925, blue: 0.980),
                patternTint: isDark ? Color(red: 0.58, green: 0.79, blue: 1.0).opacity(0.18) : Color(red: 0.17, green: 0.49, blue: 0.91).opacity(0.16),
                isPixelStyle: false
            )

        case .animeSky:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.051, green: 0.082, blue: 0.149) : Color(red: 0.941, green: 0.969, blue: 1.0),
                card: isDark ? Color(red: 0.082, green: 0.122, blue: 0.208).opacity(0.92) : Color.white.opacity(0.93),
                elevated: isDark ? Color(red: 0.114, green: 0.169, blue: 0.278).opacity(0.92) : Color(red: 0.922, green: 0.969, blue: 1.0),
                hairline: isDark ? Color.white.opacity(0.09) : Color(red: 0.05, green: 0.65, blue: 0.91).opacity(0.13),
                border: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.24) : Color(red: 0.05, green: 0.65, blue: 0.91).opacity(0.22),
                accent: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color(red: 0.05, green: 0.65, blue: 0.91),
                accentSoft: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.20) : Color(red: 0.05, green: 0.65, blue: 0.91).opacity(0.14),
                userBubbleStart: isDark ? Color(red: 0.01, green: 0.52, blue: 0.78) : Color(red: 0.05, green: 0.65, blue: 0.91),
                userBubbleEnd: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97) : Color(red: 0.22, green: 0.74, blue: 0.97),
                treeGuide: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.26) : Color(red: 0.05, green: 0.65, blue: 0.91).opacity(0.25),
                shadow: isDark ? Color.black.opacity(0.38) : Color(red: 0.05, green: 0.45, blue: 0.72).opacity(0.08),
                cardRadius: baseCardRadius + 1,
                rowRadius: baseRowRadius,
                headerGlow: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.24) : Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.28),
                gradientTop: isDark ? Color(red: 0.043, green: 0.098, blue: 0.212) : Color(red: 0.729, green: 0.902, blue: 0.992),
                gradientMid: isDark ? Color(red: 0.086, green: 0.165, blue: 0.322) : Color(red: 0.878, green: 0.949, blue: 0.996),
                gradientBottom: isDark ? Color(red: 0.231, green: 0.149, blue: 0.251) : Color(red: 1.0, green: 0.929, blue: 0.835),
                patternTint: isDark ? Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.18) : Color(red: 0.05, green: 0.65, blue: 0.91).opacity(0.18),
                isPixelStyle: false
            )

        case .sakuraBreeze:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.106, green: 0.067, blue: 0.094) : Color(red: 0.992, green: 0.957, blue: 0.969),
                card: isDark ? Color(red: 0.157, green: 0.098, blue: 0.137).opacity(0.92) : Color(red: 1.0, green: 0.988, blue: 0.992).opacity(0.93),
                elevated: isDark ? Color(red: 0.204, green: 0.129, blue: 0.180).opacity(0.92) : Color(red: 0.992, green: 0.925, blue: 0.949),
                hairline: isDark ? Color(red: 0.98, green: 0.66, blue: 0.83).opacity(0.11) : Color(red: 0.93, green: 0.28, blue: 0.60).opacity(0.11),
                border: isDark ? Color(red: 0.98, green: 0.66, blue: 0.83).opacity(0.20) : Color(red: 0.93, green: 0.28, blue: 0.60).opacity(0.18),
                accent: isDark ? Color(red: 0.96, green: 0.45, blue: 0.71) : Color(red: 0.88, green: 0.32, blue: 0.53),
                accentSoft: isDark ? Color(red: 0.96, green: 0.45, blue: 0.71).opacity(0.20) : Color(red: 0.88, green: 0.32, blue: 0.53).opacity(0.13),
                userBubbleStart: isDark ? Color(red: 0.86, green: 0.30, blue: 0.53) : Color(red: 0.91, green: 0.36, blue: 0.57),
                userBubbleEnd: isDark ? Color(red: 0.94, green: 0.44, blue: 0.66) : Color(red: 0.96, green: 0.54, blue: 0.69),
                treeGuide: isDark ? Color(red: 0.96, green: 0.45, blue: 0.71).opacity(0.24) : Color(red: 0.88, green: 0.32, blue: 0.53).opacity(0.24),
                shadow: isDark ? Color.black.opacity(0.40) : Color(red: 0.71, green: 0.24, blue: 0.42).opacity(0.07),
                cardRadius: baseCardRadius + 1,
                rowRadius: baseRowRadius,
                headerGlow: isDark ? Color(red: 0.96, green: 0.45, blue: 0.71).opacity(0.22) : Color(red: 0.96, green: 0.45, blue: 0.71).opacity(0.26),
                gradientTop: isDark ? Color(red: 0.145, green: 0.075, blue: 0.125) : Color(red: 1.0, green: 0.894, blue: 0.933),
                gradientMid: isDark ? Color(red: 0.106, green: 0.067, blue: 0.094) : Color(red: 1.0, green: 0.965, blue: 0.976),
                gradientBottom: isDark ? Color(red: 0.169, green: 0.094, blue: 0.145) : Color(red: 0.961, green: 0.937, blue: 0.902),
                patternTint: isDark ? Color(red: 0.96, green: 0.45, blue: 0.71).opacity(0.18) : Color(red: 0.88, green: 0.32, blue: 0.53).opacity(0.15),
                isPixelStyle: false
            )

        case .starryGalaxy:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.027, green: 0.035, blue: 0.106) : Color(red: 0.953, green: 0.945, blue: 0.988),
                card: isDark ? Color(red: 0.075, green: 0.082, blue: 0.192).opacity(0.88) : Color.white.opacity(0.92),
                elevated: isDark ? Color(red: 0.114, green: 0.122, blue: 0.271).opacity(0.90) : Color(red: 0.929, green: 0.914, blue: 0.996),
                hairline: isDark ? Color(red: 0.77, green: 0.71, blue: 0.99).opacity(0.12) : Color(red: 0.49, green: 0.23, blue: 0.93).opacity(0.12),
                border: isDark ? Color(red: 0.65, green: 0.55, blue: 0.98).opacity(0.26) : Color(red: 0.49, green: 0.23, blue: 0.93).opacity(0.20),
                accent: isDark ? Color(red: 0.65, green: 0.55, blue: 0.98) : Color(red: 0.49, green: 0.23, blue: 0.93),
                accentSoft: isDark ? Color(red: 0.65, green: 0.55, blue: 0.98).opacity(0.20) : Color(red: 0.49, green: 0.23, blue: 0.93).opacity(0.13),
                userBubbleStart: isDark ? Color(red: 0.49, green: 0.23, blue: 0.93) : Color(red: 0.43, green: 0.16, blue: 0.85),
                userBubbleEnd: isDark ? Color(red: 0.26, green: 0.22, blue: 0.79) : Color(red: 0.31, green: 0.27, blue: 0.90),
                treeGuide: isDark ? Color(red: 0.65, green: 0.55, blue: 0.98).opacity(0.28) : Color(red: 0.49, green: 0.23, blue: 0.93).opacity(0.24),
                shadow: isDark ? Color.black.opacity(0.46) : Color(red: 0.30, green: 0.11, blue: 0.58).opacity(0.08),
                cardRadius: baseCardRadius,
                rowRadius: baseRowRadius,
                headerGlow: isDark ? Color(red: 0.65, green: 0.55, blue: 0.98).opacity(0.28) : Color(red: 0.55, green: 0.36, blue: 0.96).opacity(0.24),
                gradientTop: isDark ? Color(red: 0.024, green: 0.031, blue: 0.102) : Color(red: 0.906, green: 0.878, blue: 1.0),
                gradientMid: isDark ? Color(red: 0.078, green: 0.071, blue: 0.231) : Color(red: 0.953, green: 0.945, blue: 0.988),
                gradientBottom: isDark ? Color(red: 0.047, green: 0.122, blue: 0.220) : Color(red: 0.875, green: 0.969, blue: 0.961),
                patternTint: isDark ? Color(red: 0.77, green: 0.71, blue: 0.99).opacity(0.22) : Color(red: 0.49, green: 0.23, blue: 0.93).opacity(0.18),
                isPixelStyle: false
            )

        case .pixelRetro:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.086, green: 0.082, blue: 0.169) : Color(red: 0.957, green: 0.941, blue: 1.0),
                card: isDark ? Color(red: 0.122, green: 0.118, blue: 0.231) : Color(red: 1.0, green: 0.992, blue: 0.969),
                elevated: isDark ? Color(red: 0.165, green: 0.157, blue: 0.306) : Color(red: 0.922, green: 0.910, blue: 1.0),
                hairline: isDark ? Color(red: 0.65, green: 0.71, blue: 0.99).opacity(0.18) : Color(red: 0.29, green: 0.29, blue: 0.49).opacity(0.18),
                border: isDark ? Color(red: 0.51, green: 0.55, blue: 0.97).opacity(0.55) : Color(red: 0.29, green: 0.29, blue: 0.49).opacity(0.42),
                accent: isDark ? Color(red: 0.55, green: 0.58, blue: 1.0) : Color(red: 0.36, green: 0.36, blue: 0.90),
                accentSoft: isDark ? Color(red: 0.55, green: 0.58, blue: 1.0).opacity(0.22) : Color(red: 0.36, green: 0.36, blue: 0.90).opacity(0.15),
                userBubbleStart: Color(red: 0.36, green: 0.36, blue: 0.90),
                userBubbleEnd: Color(red: 0.48, green: 0.41, blue: 0.94),
                treeGuide: isDark ? Color(red: 0.55, green: 0.58, blue: 1.0).opacity(0.32) : Color(red: 0.36, green: 0.36, blue: 0.90).opacity(0.30),
                shadow: isDark ? Color.black.opacity(0.50) : Color(red: 0.18, green: 0.17, blue: 0.33).opacity(0.16),
                cardRadius: 7,
                rowRadius: 6,
                headerGlow: isDark ? Color(red: 0.51, green: 0.55, blue: 0.97).opacity(0.24) : Color(red: 0.49, green: 0.53, blue: 0.84).opacity(0.28),
                gradientTop: isDark ? Color(red: 0.106, green: 0.102, blue: 0.231) : Color(red: 0.722, green: 0.753, blue: 1.0),
                gradientMid: isDark ? Color(red: 0.176, green: 0.149, blue: 0.349) : Color(red: 0.906, green: 0.847, blue: 0.969),
                gradientBottom: isDark ? Color(red: 0.278, green: 0.180, blue: 0.298) : Color(red: 1.0, green: 0.890, blue: 0.827),
                patternTint: isDark ? Color(red: 0.65, green: 0.71, blue: 0.99).opacity(0.16) : Color(red: 0.29, green: 0.29, blue: 0.49).opacity(0.14),
                isPixelStyle: true
            )

        case .cyberNeon:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.031, green: 0.043, blue: 0.086) : Color(red: 0.933, green: 0.949, blue: 0.976),
                card: isDark ? Color(red: 0.063, green: 0.086, blue: 0.161).opacity(0.90) : Color.white.opacity(0.93),
                elevated: isDark ? Color(red: 0.090, green: 0.125, blue: 0.231).opacity(0.92) : Color(red: 0.910, green: 0.941, blue: 0.988),
                hairline: isDark ? Color(red: 0.58, green: 0.64, blue: 0.72).opacity(0.14) : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.08),
                border: isDark ? Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.30) : Color(red: 0.02, green: 0.71, blue: 0.83).opacity(0.28),
                accent: isDark ? Color(red: 0.13, green: 0.83, blue: 0.93) : Color(red: 0.03, green: 0.57, blue: 0.70),
                accentSoft: isDark ? Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.18) : Color(red: 0.03, green: 0.57, blue: 0.70).opacity(0.14),
                userBubbleStart: isDark ? Color(red: 0.02, green: 0.71, blue: 0.83) : Color(red: 0.03, green: 0.57, blue: 0.70),
                userBubbleEnd: isDark ? Color(red: 0.49, green: 0.23, blue: 0.93) : Color(red: 0.39, green: 0.40, blue: 0.95),
                treeGuide: isDark ? Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.30) : Color(red: 0.03, green: 0.57, blue: 0.70).opacity(0.26),
                shadow: isDark ? Color.black.opacity(0.48) : Color(red: 0.06, green: 0.09, blue: 0.16).opacity(0.07),
                cardRadius: min(baseCardRadius, 14),
                rowRadius: min(baseRowRadius, 12),
                headerGlow: isDark ? Color(red: 0.00, green: 0.94, blue: 1.0).opacity(0.20) : Color(red: 0.02, green: 0.71, blue: 0.83).opacity(0.22),
                gradientTop: isDark ? Color(red: 0.027, green: 0.043, blue: 0.094) : Color(red: 0.878, green: 0.969, blue: 0.980),
                gradientMid: isDark ? Color(red: 0.071, green: 0.090, blue: 0.212) : Color(red: 0.933, green: 0.949, blue: 1.0),
                gradientBottom: isDark ? Color(red: 0.141, green: 0.063, blue: 0.173) : Color(red: 0.988, green: 0.906, blue: 0.953),
                patternTint: isDark ? Color(red: 0.13, green: 0.83, blue: 0.93).opacity(0.14) : Color(red: 0.03, green: 0.57, blue: 0.70).opacity(0.12),
                isPixelStyle: false
            )

        case .matchaCozy:
            return ThemePalette(
                theme: theme,
                visualTheme: visualTheme,
                isDark: isDark,
                canvas: isDark ? Color(red: 0.078, green: 0.090, blue: 0.078) : Color(red: 0.965, green: 0.949, blue: 0.910),
                card: isDark ? Color(red: 0.114, green: 0.129, blue: 0.114) : Color(red: 1.0, green: 0.992, blue: 0.973),
                elevated: isDark ? Color(red: 0.145, green: 0.169, blue: 0.145) : Color(red: 0.945, green: 0.925, blue: 0.875),
                hairline: isDark ? Color.white.opacity(0.08) : Color(red: 0.47, green: 0.40, blue: 0.31).opacity(0.12),
                border: isDark ? Color(red: 0.53, green: 0.74, blue: 0.54).opacity(0.18) : Color(red: 0.36, green: 0.54, blue: 0.37).opacity(0.18),
                accent: isDark ? Color(red: 0.49, green: 0.77, blue: 0.51) : Color(red: 0.30, green: 0.49, blue: 0.31),
                accentSoft: isDark ? Color(red: 0.49, green: 0.77, blue: 0.51).opacity(0.18) : Color(red: 0.30, green: 0.49, blue: 0.31).opacity(0.13),
                userBubbleStart: isDark ? Color(red: 0.24, green: 0.43, blue: 0.25) : Color(red: 0.30, green: 0.49, blue: 0.31),
                userBubbleEnd: isDark ? Color(red: 0.32, green: 0.53, blue: 0.34) : Color(red: 0.40, green: 0.60, blue: 0.41),
                treeGuide: isDark ? Color(red: 0.49, green: 0.77, blue: 0.51).opacity(0.24) : Color(red: 0.30, green: 0.49, blue: 0.31).opacity(0.24),
                shadow: isDark ? Color.black.opacity(0.36) : Color(red: 0.33, green: 0.27, blue: 0.20).opacity(0.07),
                cardRadius: baseCardRadius,
                rowRadius: baseRowRadius,
                headerGlow: isDark ? Color(red: 0.49, green: 0.72, blue: 0.51).opacity(0.18) : Color(red: 0.36, green: 0.54, blue: 0.37).opacity(0.18),
                gradientTop: isDark ? Color(red: 0.075, green: 0.094, blue: 0.078) : Color(red: 0.953, green: 0.929, blue: 0.878),
                gradientMid: isDark ? Color(red: 0.102, green: 0.129, blue: 0.106) : Color(red: 0.973, green: 0.961, blue: 0.925),
                gradientBottom: isDark ? Color(red: 0.125, green: 0.141, blue: 0.110) : Color(red: 0.910, green: 0.937, blue: 0.894),
                patternTint: isDark ? Color(red: 0.49, green: 0.77, blue: 0.51).opacity(0.13) : Color(red: 0.36, green: 0.54, blue: 0.37).opacity(0.12),
                isPixelStyle: false
            )
        }
    }

    private static func resolveClassic(theme: AppUITheme, isDark: Bool) -> ThemePalette {
        switch theme {
        case .modularCards:
            return ThemePalette(
                theme: theme,
                visualTheme: .classic,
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
                rowRadius: 14,
                headerGlow: .clear,
                gradientTop: isDark ? Color(red: 0.055, green: 0.063, blue: 0.082) : Color(red: 0.94, green: 0.95, blue: 0.98),
                gradientMid: isDark ? Color(red: 0.075, green: 0.085, blue: 0.12) : Color(red: 0.96, green: 0.97, blue: 0.99),
                gradientBottom: isDark ? Color(red: 0.06, green: 0.08, blue: 0.14) : Color(red: 0.93, green: 0.95, blue: 0.99),
                patternTint: isDark ? Color.white.opacity(0.08) : Color.indigo.opacity(0.10),
                isPixelStyle: false
            )

        case .workspaceBento:
            return ThemePalette(
                theme: theme,
                visualTheme: .classic,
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
                rowRadius: 15,
                headerGlow: .clear,
                gradientTop: isDark ? Color(red: 0.067, green: 0.071, blue: 0.086) : Color(red: 0.969, green: 0.965, blue: 0.949),
                gradientMid: isDark ? Color(red: 0.086, green: 0.090, blue: 0.114) : Color(red: 0.980, green: 0.976, blue: 0.961),
                gradientBottom: isDark ? Color(red: 0.075, green: 0.086, blue: 0.125) : Color(red: 0.945, green: 0.941, blue: 0.922),
                patternTint: isDark ? Color.white.opacity(0.08) : Color.indigo.opacity(0.10),
                isPixelStyle: false
            )

        case .ideTree:
            return ThemePalette(
                theme: theme,
                visualTheme: .classic,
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
                rowRadius: 12,
                headerGlow: .clear,
                gradientTop: isDark ? Color(red: 0.051, green: 0.059, blue: 0.078) : Color(red: 0.941, green: 0.953, blue: 0.973),
                gradientMid: isDark ? Color(red: 0.067, green: 0.078, blue: 0.110) : Color(red: 0.961, green: 0.969, blue: 0.988),
                gradientBottom: isDark ? Color(red: 0.059, green: 0.071, blue: 0.118) : Color(red: 0.914, green: 0.929, blue: 0.961),
                patternTint: isDark ? Color.white.opacity(0.08) : Color.indigo.opacity(0.10),
                isPixelStyle: false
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

private struct AppVisualThemeKey: EnvironmentKey {
    static let defaultValue: AppVisualTheme = .classic
}

private struct AmbientEffectsEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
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

    var appVisualTheme: AppVisualTheme {
        get { self[AppVisualThemeKey.self] }
        set { self[AppVisualThemeKey.self] = newValue }
    }

    var ambientEffectsEnabled: Bool {
        get { self[AmbientEffectsEnabledKey.self] }
        set { self[AmbientEffectsEnabledKey.self] = newValue }
    }
}

// MARK: - Theme Storage Keys

enum ThemeStorageKeys {
    static let uiTheme = "appUITheme"
    static let visualTheme = "appVisualTheme"
    static let ambientEffectsEnabled = "appAmbientEffectsEnabled"
    static let appearanceMode = "appAppearanceMode"
    static let userBubbleStyle = "chatUserBubbleStyle"
    static let assistantBubbleStyle = "chatAssistantBubbleStyle"
}

// MARK: - Theme Preview Mini-Card (for Settings)

struct ThemePreviewOptionCard: View {
    let theme: AppUITheme
    let isSelected: Bool
    let previewScheme: ColorScheme
    var visualTheme: AppVisualTheme = .classic
    let onSelect: () -> Void

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: theme, visualTheme: visualTheme, colorScheme: previewScheme)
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
