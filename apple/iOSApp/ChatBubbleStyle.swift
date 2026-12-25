import SwiftUI

// MARK: - Bubble Role & Category

enum ChatBubbleRole: String, CaseIterable, Identifiable, Sendable {
    case user
    case assistant

    var id: String { rawValue }

    var label: String {
        switch self {
        case .user: "我的气泡"
        case .assistant: "AI 的气泡"
        }
    }
}

enum ChatBubbleCategory: String, CaseIterable, Identifiable, Sendable {
    case all = "推荐"
    case pets = "萌宠"
    case sweet = "甜系"
    case cool = "酷萌"
    case festive = "节日"

    var id: String { rawValue }
}

// MARK: - Selectable Cute Chat Bubble Styles (15 = 3×5 Grid)

enum ChatBubbleStyle: String, CaseIterable, Identifiable, Sendable {
    case classic
    case seaSaltCat
    case pinkBow
    case devilMeow
    case chefBunny
    case angelPolkaDot
    case sleepyCrescentCat
    case cherryPuddingBear
    case milkTeaCat
    case pinkPiggy
    case sleepySeal
    case bwStars
    case mochiPinkCat
    case pixelAppleCat
    case christmasCat

    var id: String { rawValue }

    var title: String {
        switch self {
        case .classic: "默认简约"
        case .seaSaltCat: "趴趴海盐猫"
        case .pinkBow: "粉蝴蝶结"
        case .devilMeow: "恶魔喵喵"
        case .chefBunny: "厨师小兔"
        case .angelPolkaDot: "纯白调波点"
        case .sleepyCrescentCat: "月牙瞌睡猫"
        case .cherryPuddingBear: "樱桃布丁熊"
        case .milkTeaCat: "丝滑奶茶猫"
        case .pinkPiggy: "粉色噜噜猪"
        case .sleepySeal: "困困小海豹"
        case .bwStars: "黑白星星"
        case .mochiPinkCat: "糯糯小粉猫"
        case .pixelAppleCat: "像素苹果猫"
        case .christmasCat: "圣诞小猫耳"
        }
    }

    var badge: String? {
        switch self {
        case .seaSaltCat, .milkTeaCat, .devilMeow: "热门"
        case .christmasCat: "限定"
        case .mochiPinkCat, .angelPolkaDot: "至臻"
        default: nil
        }
    }

    var category: ChatBubbleCategory {
        switch self {
        case .classic: .all
        case .seaSaltCat, .chefBunny, .sleepyCrescentCat, .pinkPiggy, .sleepySeal: .pets
        case .pinkBow, .angelPolkaDot, .cherryPuddingBear, .milkTeaCat, .mochiPinkCat: .sweet
        case .devilMeow, .bwStars, .pixelAppleCat: .cool
        case .christmasCat: .festive
        }
    }

    func matches(_ filter: ChatBubbleCategory) -> Bool {
        filter == .all || category == filter
    }
}

// MARK: - High-Contrast Ink Palette for Markdown Content

struct ChatBubbleInk: Equatable, Sendable {
    let primary: Color
    let secondary: Color
    let accent: Color
    let divider: Color
    let quoteBar: Color
    let quoteFill: Color
    let tableHeaderFill: Color
    let tableRule: Color
    let usesLightInk: Bool

    static func standard(isUser: Bool) -> ChatBubbleInk {
        if isUser {
            return ChatBubbleInk(
                primary: .white,
                secondary: .white.opacity(0.82),
                accent: .white,
                divider: .white.opacity(0.25),
                quoteBar: .white.opacity(0.6),
                quoteFill: .white.opacity(0.12),
                tableHeaderFill: .white.opacity(0.18),
                tableRule: .white.opacity(0.25),
                usesLightInk: true
            )
        } else {
            return ChatBubbleInk(
                primary: .primary,
                secondary: .secondary,
                accent: .accentColor,
                divider: .secondary.opacity(0.25),
                quoteBar: .accentColor.opacity(0.75),
                quoteFill: .secondary.opacity(0.08),
                tableHeaderFill: Color.indigo.opacity(0.10),
                tableRule: Color.primary.opacity(0.13),
                usesLightInk: false
            )
        }
    }
}

// MARK: - Resolved Appearance per Style, Role, and ColorScheme

struct ChatBubbleAppearance: Sendable {
    let fillColors: [Color]
    let strokeColor: Color
    let strokeWidth: CGFloat
    let shadowColor: Color
    let shadowRadius: CGFloat
    let shadowY: CGFloat
    let cornerRadius: CGFloat
    let ink: ChatBubbleInk
    let innerPadding: EdgeInsets
    let outerPadding: EdgeInsets
    let hasPolkaDots: Bool
    let polkaDotColor: Color
    let innerDashBorder: Color?

    static func resolve(
        style: ChatBubbleStyle,
        role: ChatBubbleRole,
        palette: ThemePalette
    ) -> ChatBubbleAppearance {
        let isDark = palette.isDark

        // Helper for light pastel bubbles (readable in both Light & Dark modes)
        func pastelInk(text: Color, accent: Color) -> ChatBubbleInk {
            ChatBubbleInk(
                primary: text,
                secondary: text.opacity(0.62),
                accent: accent,
                divider: text.opacity(0.16),
                quoteBar: accent.opacity(0.75),
                quoteFill: accent.opacity(0.09),
                tableHeaderFill: accent.opacity(0.14),
                tableRule: text.opacity(0.16),
                usesLightInk: false
            )
        }

        func darkInk(accent: Color) -> ChatBubbleInk {
            ChatBubbleInk(
                primary: Color(red: 0.97, green: 0.97, blue: 0.99),
                secondary: Color.white.opacity(0.70),
                accent: accent,
                divider: Color.white.opacity(0.20),
                quoteBar: accent.opacity(0.85),
                quoteFill: Color.white.opacity(0.10),
                tableHeaderFill: accent.opacity(0.24),
                tableRule: Color.white.opacity(0.20),
                usesLightInk: true
            )
        }

        switch style {
        case .classic:
            if role == .user {
                return ChatBubbleAppearance(
                    fillColors: [palette.userBubbleStart, palette.userBubbleEnd],
                    strokeColor: .clear,
                    strokeWidth: 0,
                    shadowColor: palette.accent.opacity(isDark ? 0.24 : 0.16),
                    shadowRadius: 4,
                    shadowY: 2,
                    cornerRadius: 16,
                    ink: .standard(isUser: true),
                    innerPadding: EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12),
                    outerPadding: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
                    hasPolkaDots: false,
                    polkaDotColor: .clear,
                    innerDashBorder: nil
                )
            } else {
                return ChatBubbleAppearance(
                    fillColors: [palette.card, palette.card],
                    strokeColor: palette.border,
                    strokeWidth: 0.8,
                    shadowColor: palette.shadow,
                    shadowRadius: 4,
                    shadowY: 1,
                    cornerRadius: 16,
                    ink: .standard(isUser: false),
                    innerPadding: EdgeInsets(top: 9, leading: 12, bottom: 9, trailing: 12),
                    outerPadding: EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0),
                    hasPolkaDots: false,
                    polkaDotColor: .clear,
                    innerDashBorder: nil
                )
            }

        case .seaSaltCat:
            let bgTop = isDark ? Color(red: 0.17, green: 0.24, blue: 0.31) : Color(red: 0.91, green: 0.96, blue: 1.00)
            let bgBot = isDark ? Color(red: 0.13, green: 0.19, blue: 0.27) : Color(red: 0.84, green: 0.92, blue: 0.99)
            let stroke = isDark ? Color(red: 0.56, green: 0.77, blue: 0.94) : Color(red: 0.62, green: 0.78, blue: 0.92)
            let ink = isDark
                ? darkInk(accent: Color(red: 0.62, green: 0.85, blue: 1.0))
                : pastelInk(text: Color(red: 0.16, green: 0.24, blue: 0.34), accent: Color(red: 0.24, green: 0.52, blue: 0.82))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.8,
                shadowColor: stroke.opacity(isDark ? 0.25 : 0.28),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 20,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 11, leading: 6, bottom: 7, trailing: 6),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .pinkBow:
            let bgTop = isDark ? Color(red: 0.29, green: 0.18, blue: 0.22) : Color(red: 1.00, green: 0.94, blue: 0.96)
            let bgBot = isDark ? Color(red: 0.24, green: 0.14, blue: 0.19) : Color(red: 1.00, green: 0.88, blue: 0.92)
            let stroke = isDark ? Color(red: 0.95, green: 0.62, blue: 0.72) : Color(red: 0.96, green: 0.65, blue: 0.74)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.72, blue: 0.82))
                : pastelInk(text: Color(red: 0.36, green: 0.16, blue: 0.22), accent: Color(red: 0.86, green: 0.34, blue: 0.52))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.8,
                shadowColor: stroke.opacity(0.28),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 21,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
                outerPadding: EdgeInsets(top: 9, leading: 7, bottom: 4, trailing: 4),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: stroke.opacity(0.45)
            )

        case .devilMeow:
            let bgTop = isDark ? Color(red: 0.14, green: 0.14, blue: 0.18) : Color(red: 0.19, green: 0.19, blue: 0.23)
            let bgBot = isDark ? Color(red: 0.09, green: 0.09, blue: 0.12) : Color(red: 0.12, green: 0.12, blue: 0.15)
            let stroke = Color(red: 0.95, green: 0.45, blue: 0.58).opacity(0.72)
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.4,
                shadowColor: Color.black.opacity(0.35),
                shadowRadius: 8,
                shadowY: 3,
                cornerRadius: 20,
                ink: darkInk(accent: Color(red: 1.0, green: 0.56, blue: 0.68)),
                innerPadding: EdgeInsets(top: 11, leading: 14, bottom: 11, trailing: 14),
                outerPadding: EdgeInsets(top: 13, leading: 8, bottom: 7, trailing: 8),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .chefBunny:
            let bgTop = isDark ? Color(red: 0.22, green: 0.21, blue: 0.24) : Color(red: 1.00, green: 0.99, blue: 0.99)
            let bgBot = isDark ? Color(red: 0.18, green: 0.17, blue: 0.20) : Color(red: 0.98, green: 0.96, blue: 0.97)
            let stroke = isDark ? Color(red: 0.85, green: 0.72, blue: 0.76) : Color(red: 0.78, green: 0.68, blue: 0.71)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.75, blue: 0.82))
                : pastelInk(text: Color(red: 0.28, green: 0.22, blue: 0.24), accent: Color(red: 0.84, green: 0.44, blue: 0.54))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.7,
                shadowColor: Color.black.opacity(isDark ? 0.28 : 0.08),
                shadowRadius: 5,
                shadowY: 2,
                cornerRadius: 20,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
                outerPadding: EdgeInsets(top: 13, leading: 9, bottom: 5, trailing: 9),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .angelPolkaDot:
            let bgTop = isDark ? Color(red: 0.20, green: 0.22, blue: 0.26) : Color(red: 0.99, green: 0.995, blue: 1.00)
            let bgBot = isDark ? Color(red: 0.16, green: 0.18, blue: 0.22) : Color(red: 0.95, green: 0.96, blue: 0.98)
            let stroke = isDark ? Color(red: 0.76, green: 0.80, blue: 0.88) : Color(red: 0.75, green: 0.77, blue: 0.82)
            let ink = isDark
                ? darkInk(accent: Color(red: 0.78, green: 0.86, blue: 1.0))
                : pastelInk(text: Color(red: 0.22, green: 0.24, blue: 0.30), accent: Color(red: 0.44, green: 0.52, blue: 0.78))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.6,
                shadowColor: stroke.opacity(0.24),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 20,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
                outerPadding: EdgeInsets(top: 12, leading: 10, bottom: 6, trailing: 10),
                hasPolkaDots: true,
                polkaDotColor: isDark ? Color.white.opacity(0.08) : Color(red: 0.68, green: 0.72, blue: 0.80).opacity(0.28),
                innerDashBorder: nil
            )

        case .sleepyCrescentCat:
            let bgTop = isDark ? Color(red: 0.18, green: 0.20, blue: 0.27) : Color(red: 0.99, green: 0.99, blue: 1.00)
            let bgBot = isDark ? Color(red: 0.14, green: 0.16, blue: 0.23) : Color(red: 0.94, green: 0.96, blue: 1.00)
            let stroke = isDark ? Color(red: 0.66, green: 0.73, blue: 0.89) : Color(red: 0.56, green: 0.63, blue: 0.78)
            let ink = isDark
                ? darkInk(accent: Color(red: 0.98, green: 0.84, blue: 0.45))
                : pastelInk(text: Color(red: 0.20, green: 0.24, blue: 0.35), accent: Color(red: 0.36, green: 0.46, blue: 0.74))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.9,
                shadowColor: stroke.opacity(0.24),
                shadowRadius: 5,
                shadowY: 2,
                cornerRadius: 19,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 14, leading: 6, bottom: 7, trailing: 7),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .cherryPuddingBear:
            let bgTop = isDark ? Color(red: 0.26, green: 0.21, blue: 0.17) : Color(red: 1.00, green: 0.98, blue: 0.93)
            let bgBot = isDark ? Color(red: 0.21, green: 0.16, blue: 0.13) : Color(red: 0.99, green: 0.94, blue: 0.85)
            let stroke = isDark ? Color(red: 0.82, green: 0.64, blue: 0.48) : Color(red: 0.68, green: 0.49, blue: 0.36)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.76, blue: 0.50))
                : pastelInk(text: Color(red: 0.32, green: 0.20, blue: 0.13), accent: Color(red: 0.80, green: 0.30, blue: 0.30))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.9,
                shadowColor: stroke.opacity(0.24),
                shadowRadius: 5,
                shadowY: 2,
                cornerRadius: 19,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 15, leading: 6, bottom: 7, trailing: 6),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .milkTeaCat:
            let bgTop = isDark ? Color(red: 0.25, green: 0.21, blue: 0.18) : Color(red: 0.98, green: 0.94, blue: 0.88)
            let bgBot = isDark ? Color(red: 0.20, green: 0.17, blue: 0.14) : Color(red: 0.94, green: 0.88, blue: 0.80)
            let stroke = isDark ? Color(red: 0.80, green: 0.68, blue: 0.56) : Color(red: 0.70, green: 0.58, blue: 0.47)
            let ink = isDark
                ? darkInk(accent: Color(red: 0.98, green: 0.82, blue: 0.58))
                : pastelInk(text: Color(red: 0.30, green: 0.22, blue: 0.16), accent: Color(red: 0.65, green: 0.44, blue: 0.24))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.8,
                shadowColor: stroke.opacity(0.24),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 19,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 13, leading: 6, bottom: 8, trailing: 7),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .pinkPiggy:
            let bgTop = isDark ? Color(red: 0.29, green: 0.19, blue: 0.22) : Color(red: 1.00, green: 0.96, blue: 0.97)
            let bgBot = isDark ? Color(red: 0.24, green: 0.15, blue: 0.18) : Color(red: 1.00, green: 0.91, blue: 0.94)
            let stroke = isDark ? Color(red: 0.93, green: 0.63, blue: 0.70) : Color(red: 0.86, green: 0.53, blue: 0.60)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.72, blue: 0.80))
                : pastelInk(text: Color(red: 0.36, green: 0.18, blue: 0.22), accent: Color(red: 0.85, green: 0.36, blue: 0.48))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.9,
                shadowColor: stroke.opacity(0.22),
                shadowRadius: 5,
                shadowY: 2,
                cornerRadius: 19,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 13, leading: 6, bottom: 7, trailing: 7),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .sleepySeal:
            let bgTop = isDark ? Color(red: 0.18, green: 0.22, blue: 0.26) : Color(red: 0.97, green: 0.99, blue: 1.00)
            let bgBot = isDark ? Color(red: 0.14, green: 0.18, blue: 0.22) : Color(red: 0.91, green: 0.95, blue: 0.98)
            let stroke = isDark ? Color(red: 0.65, green: 0.76, blue: 0.86) : Color(red: 0.66, green: 0.75, blue: 0.84)
            let ink = isDark
                ? darkInk(accent: Color(red: 0.66, green: 0.86, blue: 1.0))
                : pastelInk(text: Color(red: 0.19, green: 0.26, blue: 0.33), accent: Color(red: 0.28, green: 0.54, blue: 0.76))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.7,
                shadowColor: stroke.opacity(0.24),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 22,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
                outerPadding: EdgeInsets(top: 11, leading: 6, bottom: 6, trailing: 8),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .bwStars:
            let bgTop = isDark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.10, green: 0.10, blue: 0.12)
            let bgBot = isDark ? Color(red: 0.05, green: 0.05, blue: 0.07) : Color(red: 0.04, green: 0.04, blue: 0.06)
            let stroke = isDark ? Color.white.opacity(0.28) : Color.black.opacity(0.18)
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.3,
                shadowColor: Color.black.opacity(0.32),
                shadowRadius: 7,
                shadowY: 3,
                cornerRadius: 19,
                ink: darkInk(accent: Color(red: 0.95, green: 0.95, blue: 1.0)),
                innerPadding: EdgeInsets(top: 10, leading: 15, bottom: 10, trailing: 15),
                outerPadding: EdgeInsets(top: 9, leading: 8, bottom: 7, trailing: 8),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .mochiPinkCat:
            let bgTop = isDark ? Color(red: 0.28, green: 0.19, blue: 0.24) : Color(red: 1.00, green: 0.94, blue: 0.97)
            let bgBot = isDark ? Color(red: 0.23, green: 0.15, blue: 0.20) : Color(red: 0.99, green: 0.87, blue: 0.93)
            let stroke = isDark ? Color(red: 0.96, green: 0.66, blue: 0.78) : Color(red: 0.91, green: 0.60, blue: 0.72)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.74, blue: 0.86))
                : pastelInk(text: Color(red: 0.35, green: 0.16, blue: 0.25), accent: Color(red: 0.85, green: 0.35, blue: 0.56))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.8,
                shadowColor: stroke.opacity(0.26),
                shadowRadius: 6,
                shadowY: 2,
                cornerRadius: 19,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 13, leading: 8, bottom: 8, trailing: 8),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: nil
            )

        case .pixelAppleCat:
            let bgTop = isDark ? Color(red: 0.24, green: 0.19, blue: 0.21) : Color(red: 1.00, green: 0.97, blue: 0.97)
            let bgBot = isDark ? Color(red: 0.20, green: 0.15, blue: 0.17) : Color(red: 0.99, green: 0.92, blue: 0.93)
            let stroke = isDark ? Color(red: 0.92, green: 0.52, blue: 0.56) : Color(red: 0.88, green: 0.44, blue: 0.48)
            let ink = isDark
                ? darkInk(accent: Color(red: 1.0, green: 0.64, blue: 0.66))
                : pastelInk(text: Color(red: 0.32, green: 0.17, blue: 0.18), accent: Color(red: 0.82, green: 0.24, blue: 0.28))
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.6,
                shadowColor: stroke.opacity(0.22),
                shadowRadius: 5,
                shadowY: 2,
                cornerRadius: 16,
                ink: ink,
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 12, leading: 7, bottom: 8, trailing: 7),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: stroke.opacity(0.32)
            )

        case .christmasCat:
            let bgTop = isDark ? Color(red: 0.56, green: 0.14, blue: 0.16) : Color(red: 0.78, green: 0.18, blue: 0.20)
            let bgBot = isDark ? Color(red: 0.42, green: 0.09, blue: 0.12) : Color(red: 0.65, green: 0.12, blue: 0.15)
            let stroke = Color(red: 0.98, green: 0.88, blue: 0.66).opacity(0.88)
            return ChatBubbleAppearance(
                fillColors: [bgTop, bgBot],
                strokeColor: stroke,
                strokeWidth: 1.7,
                shadowColor: Color(red: 0.65, green: 0.10, blue: 0.12).opacity(0.30),
                shadowRadius: 7,
                shadowY: 2,
                cornerRadius: 20,
                ink: darkInk(accent: Color(red: 1.0, green: 0.90, blue: 0.58)),
                innerPadding: EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14),
                outerPadding: EdgeInsets(top: 14, leading: 8, bottom: 6, trailing: 7),
                hasPolkaDots: false,
                polkaDotColor: .clear,
                innerDashBorder: Color.white.opacity(0.28)
            )
        }
    }
}

// MARK: - SwiftUI Environment Keys

private struct UserBubbleStyleKey: EnvironmentKey {
    static let defaultValue: ChatBubbleStyle = .classic
}

private struct AssistantBubbleStyleKey: EnvironmentKey {
    static let defaultValue: ChatBubbleStyle = .classic
}

extension EnvironmentValues {
    var userBubbleStyle: ChatBubbleStyle {
        get { self[UserBubbleStyleKey.self] }
        set { self[UserBubbleStyleKey.self] = newValue }
    }

    var assistantBubbleStyle: ChatBubbleStyle {
        get { self[AssistantBubbleStyleKey.self] }
        set { self[AssistantBubbleStyleKey.self] = newValue }
    }
}

// MARK: - Reusable Styled Chat Bubble Container

struct StyledChatBubble<Content: View>: View {
    let style: ChatBubbleStyle
    let role: ChatBubbleRole
    let palette: ThemePalette
    let isCompactPreview: Bool
    @ViewBuilder let content: (ChatBubbleAppearance) -> Content

    init(
        style: ChatBubbleStyle,
        role: ChatBubbleRole,
        palette: ThemePalette,
        isCompactPreview: Bool = false,
        @ViewBuilder content: @escaping (ChatBubbleAppearance) -> Content
    ) {
        self.style = style
        self.role = role
        self.palette = palette
        self.isCompactPreview = isCompactPreview
        self.content = content
    }

    private var appearance: ChatBubbleAppearance {
        ChatBubbleAppearance.resolve(style: style, role: role, palette: palette)
    }

    var body: some View {
        let resolved = appearance
        let isMirrored = role == .assistant
        let shape = RoundedRectangle(cornerRadius: resolved.cornerRadius, style: .continuous)
        let effectiveOuterPadding = isMirrored
            ? EdgeInsets(
                top: resolved.outerPadding.top,
                leading: resolved.outerPadding.trailing,
                bottom: resolved.outerPadding.bottom,
                trailing: resolved.outerPadding.leading
            )
            : resolved.outerPadding

        content(resolved)
            .padding(isCompactPreview ? EdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10) : resolved.innerPadding)
            .background {
                ZStack {
                    shape.fill(
                        LinearGradient(
                            colors: resolved.fillColors,
                            startPoint: isMirrored ? .topTrailing : .topLeading,
                            endPoint: isMirrored ? .bottomLeading : .bottomTrailing
                        )
                    )
                    if resolved.hasPolkaDots {
                        PolkaDotPatternView(dotColor: resolved.polkaDotColor)
                            .clipShape(shape)
                    }
                    if let dashColor = resolved.innerDashBorder {
                        shape
                            .inset(by: 3.5)
                            .stroke(dashColor, style: StrokeStyle(lineWidth: 1, dash: [3.5, 3.5]))
                    }
                }
            }
            .overlay {
                if resolved.strokeWidth > 0 {
                    shape.stroke(resolved.strokeColor, lineWidth: resolved.strokeWidth)
                }
            }
            .overlay {
                if style != .classic {
                    ChatBubbleOrnamentLayer(
                        style: style,
                        isDark: palette.isDark,
                        scale: isCompactPreview ? 0.78 : 1.0,
                        isMirrored: isMirrored
                    )
                    .allowsHitTesting(false)
                }
            }
            .shadow(color: resolved.shadowColor, radius: resolved.shadowRadius, y: resolved.shadowY)
            .padding(isCompactPreview ? .init() : effectiveOuterPadding)
    }
}

// MARK: - Subtle Polka Dot Pattern

private struct PolkaDotPatternView: View {
    let dotColor: Color

    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 14
            let r: CGFloat = 2.1
            var row = 0
            var y: CGFloat = 6
            while y < size.height {
                var x: CGFloat = row.isMultiple(of: 2) ? 6 : 13
                while x < size.width {
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                        with: .color(dotColor)
                    )
                    x += step
                }
                y += step
                row += 1
            }
        }
    }
}

// MARK: - Hand-Crafted Vector Ornaments (9-Slice-Safe Corner Anchoring)

private struct ChatBubbleOrnamentLayer: View {
    let style: ChatBubbleStyle
    let isDark: Bool
    let scale: CGFloat
    var isMirrored: Bool = false

    var body: some View {
        ornamentContent
            .scaleEffect(x: isMirrored ? -1 : 1, y: 1)
    }

    @ViewBuilder
    private var ornamentContent: some View {
        switch style {
        case .classic:
            EmptyView()

        case .seaSaltCat:
            seaSaltCatOrnaments

        case .pinkBow:
            pinkBowOrnaments

        case .devilMeow:
            devilMeowOrnaments

        case .chefBunny:
            chefBunnyOrnaments

        case .angelPolkaDot:
            angelPolkaDotOrnaments

        case .sleepyCrescentCat:
            sleepyCrescentCatOrnaments

        case .cherryPuddingBear:
            cherryPuddingBearOrnaments

        case .milkTeaCat:
            milkTeaCatOrnaments

        case .pinkPiggy:
            pinkPiggyOrnaments

        case .sleepySeal:
            sleepySealOrnaments

        case .bwStars:
            bwStarsOrnaments

        case .mochiPinkCat:
            mochiPinkCatOrnaments

        case .pixelAppleCat:
            pixelAppleCatOrnaments

        case .christmasCat:
            christmasCatOrnaments
        }
    }

    // 1. 趴趴海盐猫
    private var seaSaltCatOrnaments: some View {
        let earStroke = isDark ? Color(red: 0.62, green: 0.82, blue: 0.97) : Color(red: 0.56, green: 0.74, blue: 0.90)
        let earFill = isDark ? Color(red: 0.22, green: 0.30, blue: 0.38) : Color(red: 0.94, green: 0.98, blue: 1.0)
        let innerPink = Color(red: 0.78, green: 0.90, blue: 0.99)
        return ZStack {
            // Left & Right soft cat ears along top edge
            HStack(spacing: 0) {
                CatEarBadge(fill: earFill, inner: innerPink, stroke: earStroke, tilt: -14)
                    .padding(.leading, 14 * scale)
                Spacer(minLength: 16 * scale)
                CatEarBadge(fill: earFill, inner: innerPink, stroke: earStroke, tilt: 14)
                    .padding(.trailing, 14 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .offset(y: -10 * scale)

            // Cute top-left >◡< and sea-salt bubbles
            HStack(spacing: 3 * scale) {
                Text(">◡<")
                    .font(.system(size: 8.5 * scale, weight: .bold, design: .rounded))
                    .foregroundStyle(earStroke)
                Circle().fill(Color(red: 0.68, green: 0.87, blue: 1.0)).frame(width: 4.5 * scale, height: 4.5 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: -5 * scale, y: -11 * scale)

            // Bottom-right lying sea-salt kitty + sparkle
            HStack(spacing: 2 * scale) {
                SparkleStarShape()
                    .fill(Color(red: 0.58, green: 0.82, blue: 0.99))
                    .frame(width: 8 * scale, height: 8 * scale)
                MiniLyingCat(
                    bodyColor: isDark ? Color(red: 0.88, green: 0.94, blue: 1.0) : .white,
                    strokeColor: earStroke,
                    blushColor: Color(red: 0.68, green: 0.86, blue: 1.0)
                )
                .frame(width: 26 * scale, height: 15 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .offset(x: 5 * scale, y: 6 * scale)

            // Bottom-left tiny paw print
            MiniPawBadge(color: earStroke)
                .frame(width: 11 * scale, height: 10 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .offset(x: 6 * scale, y: 5 * scale)
        }
    }

    // 2. 粉蝴蝶结
    private var pinkBowOrnaments: some View {
        let bowFill = Color(red: 1.00, green: 0.78, blue: 0.85)
        let bowStroke = Color(red: 0.90, green: 0.49, blue: 0.62)
        return ZStack {
            RibbonBowView(fill: bowFill, stroke: bowStroke)
                .frame(width: 28 * scale, height: 22 * scale)
                .rotationEffect(.degrees(-14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -6 * scale, y: -8 * scale)

            HStack(spacing: 2 * scale) {
                Image(systemName: "heart.fill")
                    .font(.system(size: 7.5 * scale))
                    .foregroundStyle(bowStroke)
                Image(systemName: "heart.fill")
                    .font(.system(size: 5.5 * scale))
                    .foregroundStyle(bowFill)
                    .offset(y: -3 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .offset(x: 2 * scale, y: 4 * scale)
        }
    }

    // 3. 恶魔喵喵
    private var devilMeowOrnaments: some View {
        let wingColor = Color(red: 0.14, green: 0.14, blue: 0.18)
        let wingStroke = Color(red: 0.95, green: 0.45, blue: 0.58)
        let hornRed = Color(red: 0.95, green: 0.28, blue: 0.38)
        return ZStack {
            // Top-left dark devil cat peeking
            DevilCatHead(bodyColor: wingColor, hornColor: hornRed, eyeColor: Color(red: 1.0, green: 0.76, blue: 0.84))
                .frame(width: 24 * scale, height: 20 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 2 * scale, y: -12 * scale)

            // Top-right mini bat wing + red horn spark
            HStack(spacing: 2 * scale) {
                MiniBatWing(fill: wingColor, stroke: wingStroke)
                    .frame(width: 18 * scale, height: 12 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .offset(x: 6 * scale, y: -6 * scale)

            // Bottom-right =ᗜ·ᗜ= & gothic cross sparkle
            HStack(spacing: 3 * scale) {
                Text("=ᗜ·ᗜ=")
                    .font(.system(size: 8 * scale, weight: .bold, design: .rounded))
                    .foregroundStyle(Color(red: 1.0, green: 0.68, blue: 0.78))
                SparkleStarShape()
                    .fill(hornRed)
                    .frame(width: 8 * scale, height: 8 * scale)
            }
            .padding(.horizontal, 4 * scale)
            .padding(.vertical, 1 * scale)
            .background(Color(red: 0.10, green: 0.10, blue: 0.13).opacity(0.92), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .offset(x: -4 * scale, y: 6 * scale)
        }
    }

    // 4. 厨师小兔
    private var chefBunnyOrnaments: some View {
        let earOuter = isDark ? Color(red: 0.30, green: 0.28, blue: 0.32) : Color.white
        let earInner = Color(red: 1.0, green: 0.80, blue: 0.86)
        let stroke = isDark ? Color(red: 0.84, green: 0.72, blue: 0.76) : Color(red: 0.76, green: 0.65, blue: 0.69)
        return ZStack {
            // Left drooping bunny ear
            DroopyBunnyEar(outer: earOuter, inner: earInner, stroke: stroke)
                .frame(width: 13 * scale, height: 26 * scale)
                .rotationEffect(.degrees(12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .offset(x: -7 * scale, y: 2 * scale)

            // Right drooping bunny ear
            DroopyBunnyEar(outer: earOuter, inner: earInner, stroke: stroke)
                .frame(width: 13 * scale, height: 26 * scale)
                .scaleEffect(x: -1, y: 1)
                .rotationEffect(.degrees(-12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 7 * scale, y: 2 * scale)

            // Fluffy chef hat on top-left
            ChefHatBadge(fill: .white, stroke: stroke)
                .frame(width: 24 * scale, height: 18 * scale)
                .rotationEffect(.degrees(-12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 4 * scale, y: -12 * scale)
        }
    }

    // 5. 纯白调波点 (天使光环+小翅膀)
    private var angelPolkaDotOrnaments: some View {
        let stroke = isDark ? Color(red: 0.78, green: 0.82, blue: 0.90) : Color(red: 0.66, green: 0.70, blue: 0.78)
        let wingFill = isDark ? Color(red: 0.28, green: 0.30, blue: 0.36) : Color.white
        return ZStack {
            // Angel Halo top-left
            Ellipse()
                .stroke(stroke, lineWidth: 2 * scale)
                .frame(width: 18 * scale, height: 6.5 * scale)
                .rotationEffect(.degrees(-14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 2 * scale, y: -10 * scale)

            // Left & Right tiny angel wings
            MiniAngelWing(fill: wingFill, stroke: stroke)
                .frame(width: 16 * scale, height: 14 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .offset(x: -9 * scale, y: -3 * scale)

            MiniAngelWing(fill: wingFill, stroke: stroke)
                .frame(width: 16 * scale, height: 14 * scale)
                .scaleEffect(x: -1, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                .offset(x: 9 * scale, y: -3 * scale)

            // Top-right tiny heart
            Image(systemName: "heart.fill")
                .font(.system(size: 7.5 * scale))
                .foregroundStyle(stroke)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: -3 * scale, y: -8 * scale)

            // Bottom-right cute ribbon knot
            RibbonBowView(fill: wingFill, stroke: stroke)
                .frame(width: 17 * scale, height: 13 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 2 * scale, y: 5 * scale)
        }
    }

    // 6. 月牙瞌睡猫
    private var sleepyCrescentCatOrnaments: some View {
        let stroke = isDark ? Color(red: 0.68, green: 0.75, blue: 0.90) : Color(red: 0.52, green: 0.60, blue: 0.76)
        let catFill = isDark ? Color(red: 0.86, green: 0.90, blue: 0.98) : Color(red: 0.95, green: 0.97, blue: 1.0)
        return ZStack {
            // Sleepy cat head with yellow crescent on forehead
            SleepyCatHead(fill: catFill, stroke: stroke, crescentColor: Color(red: 0.98, green: 0.82, blue: 0.34))
                .frame(width: 28 * scale, height: 22 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 3 * scale, y: -13 * scale)

            // Curled tail on top-right
            CurledCatTail(fill: Color(red: 0.74, green: 0.81, blue: 0.93), stroke: stroke)
                .frame(width: 18 * scale, height: 16 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 5 * scale, y: -8 * scale)

            // Tiny Zzz floating
            Text("Zzz")
                .font(.system(size: 7.5 * scale, weight: .bold, design: .rounded))
                .foregroundStyle(stroke)
                .scaleEffect(x: isMirrored ? -1 : 1, y: 1)
                .rotationEffect(.degrees(-8))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 32 * scale, y: -11 * scale)

            // Bottom little cat feet
            BottomFeetPair(fill: catFill, stroke: stroke)
                .frame(width: 44 * scale, height: 7 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(y: 4.5 * scale)
        }
    }

    // 7. 樱桃布丁熊
    private var cherryPuddingBearOrnaments: some View {
        let stroke = isDark ? Color(red: 0.82, green: 0.64, blue: 0.48) : Color(red: 0.64, green: 0.44, blue: 0.30)
        let bearFill = Color(red: 1.00, green: 0.94, blue: 0.82)
        return ZStack {
            CherryBearHead(fill: bearFill, stroke: stroke)
                .frame(width: 30 * scale, height: 26 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 2 * scale, y: -15 * scale)

            BottomFeetPair(fill: bearFill, stroke: stroke)
                .frame(width: 46 * scale, height: 7.5 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(y: 4.5 * scale)
        }
    }

    // 8. 丝滑奶茶猫
    private var milkTeaCatOrnaments: some View {
        let stroke = isDark ? Color(red: 0.82, green: 0.70, blue: 0.58) : Color(red: 0.64, green: 0.50, blue: 0.38)
        let cream = Color(red: 1.00, green: 0.97, blue: 0.91)
        let starGold = Color(red: 0.97, green: 0.80, blue: 0.42)
        return ZStack {
            // Top-right peeking milk-tea cat
            PeekingCuteCat(fill: cream, earTint: Color(red: 0.92, green: 0.79, blue: 0.65), stroke: stroke)
                .frame(width: 24 * scale, height: 18 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: -2 * scale, y: -12 * scale)

            // Bottom-right chubby milk-tea cat sitting
            MiniLyingCat(bodyColor: cream, strokeColor: stroke, blushColor: Color(red: 0.96, green: 0.74, blue: 0.68))
                .frame(width: 26 * scale, height: 15 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 4 * scale, y: 6 * scale)

            // Left golden stars
            VStack(spacing: 2 * scale) {
                SparkleStarShape()
                    .fill(starGold)
                    .frame(width: 9 * scale, height: 9 * scale)
                Circle()
                    .fill(starGold.opacity(0.8))
                    .frame(width: 4 * scale, height: 4 * scale)
                    .offset(x: 4 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .offset(x: -5 * scale, y: 3 * scale)
        }
    }

    // 9. 粉色噜噜猪
    private var pinkPiggyOrnaments: some View {
        let pigFill = Color(red: 1.00, green: 0.84, blue: 0.88)
        let stroke = isDark ? Color(red: 0.92, green: 0.60, blue: 0.68) : Color(red: 0.84, green: 0.48, blue: 0.57)
        return ZStack {
            PinkPiggyHead(fill: pigFill, stroke: stroke)
                .frame(width: 28 * scale, height: 22 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 1 * scale, y: -12 * scale)

            RibbonBowView(fill: pigFill, stroke: stroke)
                .frame(width: 19 * scale, height: 15 * scale)
                .rotationEffect(.degrees(18))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: 5 * scale, y: -5 * scale)

            BottomFeetPair(fill: pigFill, stroke: stroke)
                .frame(width: 44 * scale, height: 7 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .offset(y: 4.5 * scale)
        }
    }

    // 10. 困困小海豹
    private var sleepySealOrnaments: some View {
        let stroke = isDark ? Color(red: 0.66, green: 0.78, blue: 0.88) : Color(red: 0.58, green: 0.69, blue: 0.80)
        let sealFill = isDark ? Color(red: 0.86, green: 0.92, blue: 0.97) : Color(red: 0.95, green: 0.98, blue: 1.0)
        return ZStack {
            // Left seal face tucked into corner
            SleepySealFace(fill: sealFill, stroke: stroke)
                .frame(width: 28 * scale, height: 18 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 3 * scale, y: -10 * scale)

            // Floating Zzz
            Text("Zzz")
                .font(.system(size: 8 * scale, weight: .bold, design: .rounded))
                .foregroundStyle(stroke)
                .scaleEffect(x: isMirrored ? -1 : 1, y: 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 33 * scale, y: -11 * scale)

            // Seal tail flipper on bottom-right
            SealTailFlipper(fill: sealFill, stroke: stroke)
                .frame(width: 16 * scale, height: 12 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 7 * scale, y: -2 * scale)
        }
    }

    // 11. 黑白星星
    private var bwStarsOrnaments: some View {
        let starFill = isDark ? Color.white : Color(red: 0.10, green: 0.10, blue: 0.12)
        let starStroke = isDark ? Color(red: 0.14, green: 0.14, blue: 0.18) : Color.white
        return ZStack {
            // Top-left cluster of crisp 4-point stars
            ZStack {
                SparkleStarShape()
                    .fill(starFill)
                    .overlay(SparkleStarShape().stroke(starStroke, lineWidth: 1.2 * scale))
                    .frame(width: 16 * scale, height: 16 * scale)
                SparkleStarShape()
                    .fill(starFill)
                    .frame(width: 7 * scale, height: 7 * scale)
                    .offset(x: 11 * scale, y: -6 * scale)
                Circle()
                    .fill(starFill)
                    .frame(width: 3.5 * scale, height: 3.5 * scale)
                    .offset(x: -9 * scale, y: 7 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: -5 * scale, y: -6 * scale)

            // Bottom-right sparkle star
            ZStack {
                SparkleStarShape()
                    .fill(starFill)
                    .overlay(SparkleStarShape().stroke(starStroke, lineWidth: 1.1 * scale))
                    .frame(width: 13 * scale, height: 13 * scale)
                Circle()
                    .fill(starFill)
                    .frame(width: 3 * scale, height: 3 * scale)
                    .offset(x: -9 * scale, y: 3 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .offset(x: 5 * scale, y: 5 * scale)
        }
    }

    // 12. 糯糯小粉猫
    private var mochiPinkCatOrnaments: some View {
        let stroke = isDark ? Color(red: 0.96, green: 0.68, blue: 0.80) : Color(red: 0.86, green: 0.52, blue: 0.66)
        let catFill = Color(red: 1.00, green: 0.96, blue: 0.98)
        return ZStack {
            PeekingCuteCat(fill: catFill, earTint: Color(red: 1.0, green: 0.78, blue: 0.88), stroke: stroke)
                .frame(width: 24 * scale, height: 18 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 2 * scale, y: -12 * scale)

            Text("(>◡<)")
                .font(.system(size: 7.5 * scale, weight: .bold, design: .rounded))
                .foregroundStyle(stroke)
                .padding(.horizontal, 4 * scale)
                .background((isDark ? Color(red: 0.24, green: 0.16, blue: 0.21) : Color.white).opacity(0.92), in: Capsule())
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .offset(x: 4 * scale, y: 6 * scale)

            CurledCatTail(fill: Color(red: 1.0, green: 0.82, blue: 0.90), stroke: stroke)
                .frame(width: 16 * scale, height: 15 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 6 * scale, y: 2 * scale)
        }
    }

    // 13. 像素苹果猫
    private var pixelAppleCatOrnaments: some View {
        let red = Color(red: 0.92, green: 0.28, blue: 0.34)
        let leaf = Color(red: 0.34, green: 0.76, blue: 0.42)
        let catStroke = isDark ? Color(red: 0.95, green: 0.74, blue: 0.78) : Color(red: 0.36, green: 0.22, blue: 0.24)
        return ZStack {
            // Pixel cat top-right
            PixelCatBadge(stroke: catStroke, blush: red.opacity(0.65))
                .frame(width: 20 * scale, height: 16 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .offset(x: -2 * scale, y: -10 * scale)

            // Pixel apple bottom-left
            PixelAppleBadge(red: red, leaf: leaf)
                .frame(width: 16 * scale, height: 16 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .offset(x: -5 * scale, y: 5 * scale)

            // Tiny pixel paw top-left
            MiniPawBadge(color: red.opacity(0.75))
                .frame(width: 10 * scale, height: 9 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: 8 * scale, y: -7 * scale)
        }
    }

    // 14. 圣诞小猫耳
    private var christmasCatOrnaments: some View {
        let gold = Color(red: 1.00, green: 0.88, blue: 0.50)
        return ZStack {
            SantaHatBadge()
                .frame(width: 26 * scale, height: 22 * scale)
                .rotationEffect(.degrees(-14))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .offset(x: -4 * scale, y: -13 * scale)

            HStack(spacing: 3 * scale) {
                Image(systemName: "snowflake")
                    .font(.system(size: 8.5 * scale, weight: .bold))
                    .foregroundStyle(.white.opacity(0.95))
                SparkleStarShape()
                    .fill(gold)
                    .frame(width: 8 * scale, height: 8 * scale)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .offset(x: -2 * scale, y: -8 * scale)

            Image(systemName: "snowflake")
                .font(.system(size: 9 * scale, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .offset(x: 4 * scale, y: 4 * scale)
        }
    }
}

// MARK: - Custom Vector Sticker Components

private struct SparkleStarShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let r = min(rect.width, rect.height) * 0.5
        let inner = r * 0.26
        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - r))
        path.addQuadCurve(to: CGPoint(x: cx + r, y: cy), control: CGPoint(x: cx + inner, y: cy - inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + r), control: CGPoint(x: cx + inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx - r, y: cy), control: CGPoint(x: cx - inner, y: cy + inner))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - r), control: CGPoint(x: cx - inner, y: cy - inner))
        path.closeSubpath()
        return path
    }
}

private struct CatEarBadge: View {
    let fill: Color
    let inner: Color
    let stroke: Color
    let tilt: Double

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var outer = Path()
            outer.move(to: CGPoint(x: w * 0.12, y: h))
            outer.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.08), control: CGPoint(x: w * 0.18, y: h * 0.16))
            outer.addQuadCurve(to: CGPoint(x: w * 0.88, y: h), control: CGPoint(x: w * 0.82, y: h * 0.16))
            outer.closeSubpath()
            ctx.fill(outer, with: .color(fill))
            ctx.stroke(outer, with: .color(stroke), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))

            var earInner = Path()
            earInner.move(to: CGPoint(x: w * 0.30, y: h * 0.88))
            earInner.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.36), control: CGPoint(x: w * 0.34, y: h * 0.42))
            earInner.addQuadCurve(to: CGPoint(x: w * 0.70, y: h * 0.88), control: CGPoint(x: w * 0.66, y: h * 0.42))
            earInner.closeSubpath()
            ctx.fill(earInner, with: .color(inner))
        }
        .frame(width: 16, height: 12)
        .rotationEffect(.degrees(tilt))
    }
}

private struct MiniLyingCat: View {
    let bodyColor: Color
    let strokeColor: Color
    let blushColor: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Chubby lying body
            let bodyRect = CGRect(x: w * 0.10, y: h * 0.28, width: w * 0.80, height: h * 0.66)
            let bodyPath = Path(roundedRect: bodyRect, cornerRadius: h * 0.34)
            ctx.fill(bodyPath, with: .color(bodyColor))
            ctx.stroke(bodyPath, with: .color(strokeColor), lineWidth: 1.5)

            // Two little ears
            for x in [w * 0.24, w * 0.44] {
                var ear = Path()
                ear.move(to: CGPoint(x: x - 3, y: h * 0.34))
                ear.addLine(to: CGPoint(x: x, y: h * 0.08))
                ear.addLine(to: CGPoint(x: x + 3, y: h * 0.34))
                ear.closeSubpath()
                ctx.fill(ear, with: .color(bodyColor))
                ctx.stroke(ear, with: .color(strokeColor), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            }

            // Cute dot eyes & blush
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.26, y: h * 0.50, width: 2.2, height: 2.2)), with: .color(strokeColor))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.40, y: h * 0.50, width: 2.2, height: 2.2)), with: .color(strokeColor))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.20, y: h * 0.58, width: 3.5, height: 2.2)), with: .color(blushColor))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.44, y: h * 0.58, width: 3.5, height: 2.2)), with: .color(blushColor))
        }
    }
}

private struct MiniPawBadge: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.24, y: h * 0.46, width: w * 0.52, height: h * 0.44)), with: .color(color))
            let toes: [(CGFloat, CGFloat)] = [(0.14, 0.22), (0.40, 0.08), (0.68, 0.22)]
            for (tx, ty) in toes {
                ctx.fill(Path(ellipseIn: CGRect(x: w * tx, y: h * ty, width: w * 0.22, height: h * 0.26)), with: .color(color))
            }
        }
    }
}

private struct RibbonBowView: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cx = w * 0.5
            let cy = h * 0.46

            // Tails
            var leftTail = Path()
            leftTail.move(to: CGPoint(x: cx - 2, y: cy + 2))
            leftTail.addLine(to: CGPoint(x: w * 0.24, y: h * 0.94))
            leftTail.addLine(to: CGPoint(x: w * 0.36, y: h * 0.84))
            leftTail.addLine(to: CGPoint(x: w * 0.42, y: h * 0.94))
            leftTail.closeSubpath()

            var rightTail = Path()
            rightTail.move(to: CGPoint(x: cx + 2, y: cy + 2))
            rightTail.addLine(to: CGPoint(x: w * 0.76, y: h * 0.94))
            rightTail.addLine(to: CGPoint(x: w * 0.64, y: h * 0.84))
            rightTail.addLine(to: CGPoint(x: w * 0.58, y: h * 0.94))
            rightTail.closeSubpath()

            ctx.fill(leftTail, with: .color(fill))
            ctx.stroke(leftTail, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
            ctx.fill(rightTail, with: .color(fill))
            ctx.stroke(rightTail, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))

            // Left & Right plump satin loops
            var leftLoop = Path()
            leftLoop.move(to: CGPoint(x: cx, y: cy))
            leftLoop.addCurve(to: CGPoint(x: cx, y: cy), control1: CGPoint(x: -w * 0.06, y: -h * 0.14), control2: CGPoint(x: -w * 0.06, y: h * 0.94))

            var rightLoop = Path()
            rightLoop.move(to: CGPoint(x: cx, y: cy))
            rightLoop.addCurve(to: CGPoint(x: cx, y: cy), control1: CGPoint(x: w * 1.06, y: -h * 0.14), control2: CGPoint(x: w * 1.06, y: h * 0.94))

            ctx.fill(leftLoop, with: .color(fill))
            ctx.stroke(leftLoop, with: .color(stroke), lineWidth: 1.4)
            ctx.fill(rightLoop, with: .color(fill))
            ctx.stroke(rightLoop, with: .color(stroke), lineWidth: 1.4)

            // Center knot
            let knot = Path(ellipseIn: CGRect(x: cx - w * 0.12, y: cy - h * 0.14, width: w * 0.24, height: h * 0.28))
            ctx.fill(knot, with: .color(fill))
            ctx.stroke(knot, with: .color(stroke), lineWidth: 1.4)
        }
    }
}

private struct DevilCatHead: View {
    let bodyColor: Color
    let hornColor: Color
    let eyeColor: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            // Little red devil horns
            var leftHorn = Path()
            leftHorn.move(to: CGPoint(x: w * 0.22, y: h * 0.40))
            leftHorn.addQuadCurve(to: CGPoint(x: w * 0.14, y: h * 0.04), control: CGPoint(x: w * 0.12, y: h * 0.22))
            leftHorn.addQuadCurve(to: CGPoint(x: w * 0.36, y: h * 0.34), control: CGPoint(x: w * 0.28, y: h * 0.18))
            leftHorn.closeSubpath()

            var rightHorn = Path()
            rightHorn.move(to: CGPoint(x: w * 0.78, y: h * 0.40))
            rightHorn.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.04), control: CGPoint(x: w * 0.88, y: h * 0.22))
            rightHorn.addQuadCurve(to: CGPoint(x: w * 0.64, y: h * 0.34), control: CGPoint(x: w * 0.72, y: h * 0.18))
            rightHorn.closeSubpath()

            ctx.fill(leftHorn, with: .color(hornColor))
            ctx.fill(rightHorn, with: .color(hornColor))

            // Round dark cat face
            let head = Path(ellipseIn: CGRect(x: w * 0.14, y: h * 0.24, width: w * 0.72, height: h * 0.70))
            ctx.fill(head, with: .color(bodyColor))
            ctx.stroke(head, with: .color(Color.white.opacity(0.25)), lineWidth: 1)

            // Cute glowing eyes
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.32, y: h * 0.52, width: 3.2, height: 3.2)), with: .color(eyeColor))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.56, y: h * 0.52, width: 3.2, height: 3.2)), with: .color(eyeColor))
        }
    }
}

private struct MiniBatWing: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h * 0.72))
            path.addQuadCurve(to: CGPoint(x: w * 0.94, y: h * 0.16), control: CGPoint(x: w * 0.44, y: h * 0.04))
            path.addQuadCurve(to: CGPoint(x: w * 0.70, y: h * 0.88), control: CGPoint(x: w * 0.78, y: h * 0.56))
            path.addQuadCurve(to: CGPoint(x: w * 0.38, y: h * 0.84), control: CGPoint(x: w * 0.56, y: h * 0.64))
            path.addQuadCurve(to: CGPoint(x: 0, y: h * 0.72), control: CGPoint(x: w * 0.20, y: h * 0.68))
            path.closeSubpath()
            ctx.fill(path, with: .color(fill))
            ctx.stroke(path, with: .color(stroke), style: StrokeStyle(lineWidth: 1.2, lineJoin: .round))
        }
    }
}

private struct DroopyBunnyEar: View {
    let outer: Color
    let inner: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let outerRect = CGRect(x: w * 0.12, y: h * 0.04, width: w * 0.76, height: h * 0.92)
            let outerPath = Path(roundedRect: outerRect, cornerRadius: w * 0.42)
            ctx.fill(outerPath, with: .color(outer))
            ctx.stroke(outerPath, with: .color(stroke), lineWidth: 1.5)

            let innerRect = CGRect(x: w * 0.30, y: h * 0.20, width: w * 0.40, height: h * 0.62)
            ctx.fill(Path(roundedRect: innerRect, cornerRadius: w * 0.22), with: .color(inner))
        }
    }
}

private struct ChefHatBadge: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Puffy cloud top
            let puffs = [
                CGRect(x: w * 0.10, y: h * 0.18, width: w * 0.36, height: h * 0.46),
                CGRect(x: w * 0.30, y: h * 0.04, width: w * 0.40, height: h * 0.52),
                CGRect(x: w * 0.54, y: h * 0.18, width: w * 0.36, height: h * 0.46)
            ]
            for rect in puffs {
                let p = Path(ellipseIn: rect)
                ctx.fill(p, with: .color(fill))
                ctx.stroke(p, with: .color(stroke), lineWidth: 1.3)
            }
            // Hat band
            let band = Path(roundedRect: CGRect(x: w * 0.20, y: h * 0.52, width: w * 0.60, height: h * 0.38), cornerRadius: 3)
            ctx.fill(band, with: .color(fill))
            ctx.stroke(band, with: .color(stroke), lineWidth: 1.4)
        }
    }
}

private struct MiniAngelWing: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var wing = Path()
            wing.move(to: CGPoint(x: w * 0.92, y: h * 0.36))
            wing.addQuadCurve(to: CGPoint(x: w * 0.10, y: h * 0.20), control: CGPoint(x: w * 0.45, y: h * 0.02))
            wing.addQuadCurve(to: CGPoint(x: w * 0.22, y: h * 0.58), control: CGPoint(x: w * 0.02, y: h * 0.48))
            wing.addQuadCurve(to: CGPoint(x: w * 0.46, y: h * 0.86), control: CGPoint(x: w * 0.20, y: h * 0.84))
            wing.addQuadCurve(to: CGPoint(x: w * 0.92, y: h * 0.70), control: CGPoint(x: w * 0.72, y: h * 0.92))
            wing.closeSubpath()
            ctx.fill(wing, with: .color(fill))
            ctx.stroke(wing, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
        }
    }
}

private struct SleepyCatHead: View {
    let fill: Color
    let stroke: Color
    let crescentColor: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Ears
            var leftEar = Path()
            leftEar.move(to: CGPoint(x: w * 0.16, y: h * 0.46))
            leftEar.addLine(to: CGPoint(x: w * 0.22, y: h * 0.08))
            leftEar.addLine(to: CGPoint(x: w * 0.42, y: h * 0.34))
            leftEar.closeSubpath()

            var rightEar = Path()
            rightEar.move(to: CGPoint(x: w * 0.84, y: h * 0.46))
            rightEar.addLine(to: CGPoint(x: w * 0.78, y: h * 0.08))
            rightEar.addLine(to: CGPoint(x: w * 0.58, y: h * 0.34))
            rightEar.closeSubpath()

            ctx.fill(leftEar, with: .color(fill))
            ctx.stroke(leftEar, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            ctx.fill(rightEar, with: .color(fill))
            ctx.stroke(rightEar, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))

            // Face oval
            let face = Path(roundedRect: CGRect(x: w * 0.12, y: h * 0.26, width: w * 0.76, height: h * 0.68), cornerRadius: h * 0.34)
            ctx.fill(face, with: .color(fill))
            ctx.stroke(face, with: .color(stroke), lineWidth: 1.5)

            // Little crescent mark on forehead
            var moon = Path()
            moon.addArc(center: CGPoint(x: w * 0.50, y: h * 0.44), radius: 2.8, startAngle: .degrees(20), endAngle: .degrees(220), clockwise: false)
            ctx.stroke(moon, with: .color(crescentColor), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))

            // Sleepy closed eyes (- -)
            var leftEye = Path()
            leftEye.move(to: CGPoint(x: w * 0.28, y: h * 0.64))
            leftEye.addQuadCurve(to: CGPoint(x: w * 0.40, y: h * 0.64), control: CGPoint(x: w * 0.34, y: h * 0.72))
            var rightEye = Path()
            rightEye.move(to: CGPoint(x: w * 0.60, y: h * 0.64))
            rightEye.addQuadCurve(to: CGPoint(x: w * 0.72, y: h * 0.64), control: CGPoint(x: w * 0.66, y: h * 0.72))
            ctx.stroke(leftEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
            ctx.stroke(rightEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
        }
    }
}

private struct CurledCatTail: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var tail = Path()
            tail.move(to: CGPoint(x: w * 0.14, y: h * 0.84))
            tail.addCurve(
                to: CGPoint(x: w * 0.74, y: h * 0.24),
                control1: CGPoint(x: w * 0.16, y: h * 0.20),
                control2: CGPoint(x: w * 0.92, y: h * 0.48)
            )
            ctx.stroke(tail, with: .color(stroke), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            ctx.stroke(tail, with: .color(fill), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        }
    }
}

private struct BottomFeetPair: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        HStack {
            Capsule()
                .fill(fill)
                .overlay(Capsule().stroke(stroke, lineWidth: 1.4))
                .frame(width: 11, height: 6.5)
            Spacer()
            Capsule()
                .fill(fill)
                .overlay(Capsule().stroke(stroke, lineWidth: 1.4))
                .frame(width: 11, height: 6.5)
        }
    }
}

private struct CherryBearHead: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            // Round bear ears
            let leftEar = Path(ellipseIn: CGRect(x: w * 0.10, y: h * 0.24, width: w * 0.24, height: w * 0.24))
            let rightEar = Path(ellipseIn: CGRect(x: w * 0.66, y: h * 0.24, width: w * 0.24, height: w * 0.24))
            ctx.fill(leftEar, with: .color(fill))
            ctx.stroke(leftEar, with: .color(stroke), lineWidth: 1.4)
            ctx.fill(rightEar, with: .color(fill))
            ctx.stroke(rightEar, with: .color(stroke), lineWidth: 1.4)

            // Bear face
            let face = Path(roundedRect: CGRect(x: w * 0.14, y: h * 0.30, width: w * 0.72, height: h * 0.64), cornerRadius: h * 0.32)
            ctx.fill(face, with: .color(fill))
            ctx.stroke(face, with: .color(stroke), lineWidth: 1.5)

            // Caramel pudding drizzle & red cherry on top
            let caramel = Path(roundedRect: CGRect(x: w * 0.30, y: h * 0.24, width: w * 0.40, height: h * 0.14), cornerRadius: 4)
            ctx.fill(caramel, with: .color(Color(red: 0.76, green: 0.45, blue: 0.22)))
            let cherry = Path(ellipseIn: CGRect(x: w * 0.42, y: h * 0.04, width: w * 0.20, height: w * 0.20))
            ctx.fill(cherry, with: .color(Color(red: 0.90, green: 0.22, blue: 0.26)))
            ctx.stroke(cherry, with: .color(stroke), lineWidth: 1)

            // Cute dot eyes & rosy cheeks
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.32, y: h * 0.56, width: 2.5, height: 2.5)), with: .color(stroke))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.60, y: h * 0.56, width: 2.5, height: 2.5)), with: .color(stroke))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.24, y: h * 0.66, width: 4, height: 2.5)), with: .color(Color(red: 1.0, green: 0.68, blue: 0.68)))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.66, y: h * 0.66, width: 4, height: 2.5)), with: .color(Color(red: 1.0, green: 0.68, blue: 0.68)))
        }
    }
}

private struct PeekingCuteCat: View {
    let fill: Color
    let earTint: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            // Cat ears
            var lEar = Path()
            lEar.move(to: CGPoint(x: w * 0.18, y: h * 0.52))
            lEar.addLine(to: CGPoint(x: w * 0.24, y: h * 0.08))
            lEar.addLine(to: CGPoint(x: w * 0.44, y: h * 0.40))
            lEar.closeSubpath()

            var rEar = Path()
            rEar.move(to: CGPoint(x: w * 0.82, y: h * 0.52))
            rEar.addLine(to: CGPoint(x: w * 0.76, y: h * 0.08))
            rEar.addLine(to: CGPoint(x: w * 0.56, y: h * 0.40))
            rEar.closeSubpath()

            ctx.fill(lEar, with: .color(earTint))
            ctx.stroke(lEar, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))
            ctx.fill(rEar, with: .color(earTint))
            ctx.stroke(rEar, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineJoin: .round))

            // Head dome
            let dome = Path(roundedRect: CGRect(x: w * 0.12, y: h * 0.30, width: w * 0.76, height: h * 0.66), cornerRadius: h * 0.34)
            ctx.fill(dome, with: .color(fill))
            ctx.stroke(dome, with: .color(stroke), lineWidth: 1.4)

            // Eyes & tiny paws gripping edge
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.34, y: h * 0.56, width: 2.3, height: 2.3)), with: .color(stroke))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.58, y: h * 0.56, width: 2.3, height: 2.3)), with: .color(stroke))
        }
    }
}

private struct PinkPiggyHead: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height

            // Piggy floppy ears
            let lEar = Path(ellipseIn: CGRect(x: w * 0.08, y: h * 0.14, width: w * 0.26, height: h * 0.30))
            let rEar = Path(ellipseIn: CGRect(x: w * 0.66, y: h * 0.14, width: w * 0.26, height: h * 0.30))
            ctx.fill(lEar, with: .color(fill))
            ctx.stroke(lEar, with: .color(stroke), lineWidth: 1.4)
            ctx.fill(rEar, with: .color(fill))
            ctx.stroke(rEar, with: .color(stroke), lineWidth: 1.4)

            // Round piggy head
            let face = Path(roundedRect: CGRect(x: w * 0.12, y: h * 0.24, width: w * 0.76, height: h * 0.70), cornerRadius: h * 0.35)
            ctx.fill(face, with: .color(fill))
            ctx.stroke(face, with: .color(stroke), lineWidth: 1.5)

            // Cute oval snout + nostrils
            let snout = Path(ellipseIn: CGRect(x: w * 0.34, y: h * 0.54, width: w * 0.32, height: h * 0.26))
            ctx.fill(snout, with: .color(Color(red: 1.0, green: 0.72, blue: 0.78)))
            ctx.stroke(snout, with: .color(stroke), lineWidth: 1.1)
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.42, y: h * 0.62, width: 1.8, height: 2.4)), with: .color(stroke))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.53, y: h * 0.62, width: 1.8, height: 2.4)), with: .color(stroke))

            // Eyes
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.26, y: h * 0.46, width: 2.3, height: 2.3)), with: .color(stroke))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.66, y: h * 0.46, width: 2.3, height: 2.3)), with: .color(stroke))
        }
    }
}

private struct SleepySealFace: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let head = Path(roundedRect: CGRect(x: w * 0.08, y: h * 0.16, width: w * 0.84, height: h * 0.78), cornerRadius: h * 0.40)
            ctx.fill(head, with: .color(fill))
            ctx.stroke(head, with: .color(stroke), lineWidth: 1.5)

            // Happy closed arcs
            var lEye = Path()
            lEye.move(to: CGPoint(x: w * 0.24, y: h * 0.54))
            lEye.addQuadCurve(to: CGPoint(x: w * 0.36, y: h * 0.54), control: CGPoint(x: w * 0.30, y: h * 0.64))
            var rEye = Path()
            rEye.move(to: CGPoint(x: w * 0.62, y: h * 0.54))
            rEye.addQuadCurve(to: CGPoint(x: w * 0.74, y: h * 0.54), control: CGPoint(x: w * 0.68, y: h * 0.64))
            ctx.stroke(lEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            ctx.stroke(rEye, with: .color(stroke), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))

            // Tiny seal nose & w-mouth
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.46, y: h * 0.56, width: 3, height: 2.2)), with: .color(stroke))
        }
    }
}

private struct SealTailFlipper: View {
    let fill: Color
    let stroke: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            var path = Path()
            path.move(to: CGPoint(x: 0, y: h * 0.52))
            path.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.12), control: CGPoint(x: w * 0.45, y: h * 0.12))
            path.addQuadCurve(to: CGPoint(x: w * 0.52, y: h * 0.52), control: CGPoint(x: w * 0.82, y: h * 0.44))
            path.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.88), control: CGPoint(x: w * 0.82, y: h * 0.62))
            path.addQuadCurve(to: CGPoint(x: 0, y: h * 0.52), control: CGPoint(x: w * 0.45, y: h * 0.90))
            path.closeSubpath()
            ctx.fill(path, with: .color(fill))
            ctx.stroke(path, with: .color(stroke), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
        }
    }
}

private struct PixelCatBadge: View {
    let stroke: Color
    let blush: Color

    var body: some View {
        Canvas { ctx, size in
            let p = min(size.width / 8, size.height / 6)
            func px(_ x: Int, _ y: Int, _ color: Color) {
                ctx.fill(Path(CGRect(x: CGFloat(x) * p, y: CGFloat(y) * p, width: p + 0.3, height: p + 0.3)), with: .color(color))
            }
            // White fill
            for x in 1...6 {
                for y in 2...5 { px(x, y, .white) }
            }
            // Ears
            px(1, 0, stroke); px(6, 0, stroke)
            px(1, 1, stroke); px(2, 1, stroke); px(5, 1, stroke); px(6, 1, stroke)
            // Top & sides
            for x in 2...5 { px(x, 2, stroke) }
            for y in 2...5 { px(0, y, stroke); px(7, y, stroke) }
            for x in 1...6 { px(x, 5, stroke) }
            // Eyes & blush
            px(2, 3, stroke); px(5, 3, stroke)
            px(1, 4, blush); px(6, 4, blush)
        }
    }
}

private struct PixelAppleBadge: View {
    let red: Color
    let leaf: Color

    var body: some View {
        Canvas { ctx, size in
            let p = min(size.width, size.height) / 6
            func px(_ x: Int, _ y: Int, _ color: Color) {
                ctx.fill(Path(CGRect(x: CGFloat(x) * p, y: CGFloat(y) * p, width: p + 0.3, height: p + 0.3)), with: .color(color))
            }
            px(3, 0, leaf); px(4, 0, leaf)
            px(2, 1, Color(red: 0.48, green: 0.30, blue: 0.18))
            for x in 1...4 { px(x, 2, red) }
            for x in 0...5 { px(x, 3, red); px(x, 4, red) }
            for x in 1...4 { px(x, 5, red) }
            px(1, 3, Color.white.opacity(0.75))
        }
    }
}

private struct SantaHatBadge: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            // Red hat cone
            var cone = Path()
            cone.move(to: CGPoint(x: w * 0.12, y: h * 0.72))
            cone.addQuadCurve(to: CGPoint(x: w * 0.68, y: h * 0.08), control: CGPoint(x: w * 0.24, y: h * 0.12))
            cone.addQuadCurve(to: CGPoint(x: w * 0.86, y: h * 0.72), control: CGPoint(x: w * 0.72, y: h * 0.34))
            cone.closeSubpath()
            ctx.fill(cone, with: .color(Color(red: 0.86, green: 0.14, blue: 0.18)))
            ctx.stroke(cone, with: .color(Color(red: 0.58, green: 0.08, blue: 0.10)), lineWidth: 1.2)

            // White fluffy brim
            let brim = Path(roundedRect: CGRect(x: w * 0.06, y: h * 0.64, width: w * 0.84, height: h * 0.26), cornerRadius: h * 0.13)
            ctx.fill(brim, with: .color(.white))
            ctx.stroke(brim, with: .color(Color.black.opacity(0.12)), lineWidth: 1)

            // White pom-pom
            let pom = Path(ellipseIn: CGRect(x: w * 0.62, y: h * 0.02, width: w * 0.26, height: w * 0.26))
            ctx.fill(pom, with: .color(.white))
            ctx.stroke(pom, with: .color(Color.black.opacity(0.12)), lineWidth: 1)
        }
    }
}
