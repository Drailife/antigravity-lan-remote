import SwiftUI
import UIKit

// MARK: - Unified Compact Popover Menu

/// Lightweight, compact popover menu replacing iOS 26's oversized native `Menu`
/// for pill selectors, composer controls, and toolbar action menus.
struct CompactPopoverButton<Label: View, MenuContent: View>: View {
    let arrowEdge: Edge
    let width: CGFloat
    let maxHeight: CGFloat?
    let disabled: Bool
    @ViewBuilder let menuContent: (_ dismiss: @escaping () -> Void, _ dismissThen: @escaping (@MainActor @escaping () -> Void) -> Void) -> MenuContent
    @ViewBuilder let label: () -> Label

    @State private var isPresented = false
    @Environment(\.appUITheme) private var appUITheme
    @Environment(\.appVisualTheme) private var appVisualTheme
    @Environment(\.colorScheme) private var colorScheme

    init(
        arrowEdge: Edge = .bottom,
        width: CGFloat = 176,
        maxHeight: CGFloat? = 320,
        disabled: Bool = false,
        @ViewBuilder content: @escaping (_ dismiss: @escaping () -> Void, _ dismissThen: @escaping (@MainActor @escaping () -> Void) -> Void) -> MenuContent,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.arrowEdge = arrowEdge
        self.width = width
        self.maxHeight = maxHeight
        self.disabled = disabled
        self.menuContent = content
        self.label = label
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: appUITheme, visualTheme: appVisualTheme, colorScheme: colorScheme)
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            isPresented.toggle()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .popover(
            isPresented: $isPresented,
            attachmentAnchor: .rect(.bounds),
            arrowEdge: arrowEdge
        ) {
            popoverBody
                .frame(width: width)
                .presentationCompactAdaptation(.popover)
        }
    }

    @ViewBuilder
    private var popoverBody: some View {
        let dismissAction: () -> Void = {
            isPresented = false
        }
        let dismissThenAction: (@MainActor @escaping () -> Void) -> Void = { next in
            isPresented = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(90))
                next()
            }
        }

        let stack = VStack(alignment: .leading, spacing: 2) {
            menuContent(dismissAction, dismissThenAction)
        }
        .padding(6)

        if let maxHeight {
            ViewThatFits(in: .vertical) {
                stack
                ScrollView(.vertical, showsIndicators: false) {
                    stack
                }
                .frame(maxHeight: maxHeight)
            }
            .background(palette.isDark ? palette.elevated.opacity(0.45) : Color.clear)
        } else {
            stack
                .background(palette.isDark ? palette.elevated.opacity(0.45) : Color.clear)
        }
    }
}

struct CompactMenuSectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.top, 5)
            .padding(.bottom, 2)
    }
}

struct CompactMenuDivider: View {
    @Environment(\.appUITheme) private var appUITheme
    @Environment(\.appVisualTheme) private var appVisualTheme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = ThemePalette.resolve(theme: appUITheme, visualTheme: appVisualTheme, colorScheme: colorScheme)
        Rectangle()
            .fill(palette.hairline)
            .frame(height: 0.6)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
    }
}

struct CompactMenuRow: View {
    let title: String
    let subtitle: String?
    let badge: String?
    let badgeTint: Color
    let systemImage: String?
    let isSelected: Bool
    let tint: Color?
    let isDestructive: Bool
    let action: () -> Void

    @Environment(\.appUITheme) private var appUITheme
    @Environment(\.appVisualTheme) private var appVisualTheme
    @Environment(\.colorScheme) private var colorScheme

    init(
        _ title: String,
        subtitle: String? = nil,
        badge: String? = nil,
        badgeTint: Color = .orange,
        systemImage: String? = nil,
        isSelected: Bool = false,
        tint: Color? = nil,
        isDestructive: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.badgeTint = badgeTint
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.tint = tint
        self.isDestructive = isDestructive
        self.action = action
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: appUITheme, visualTheme: appVisualTheme, colorScheme: colorScheme)
    }

    var body: some View {
        let activeTint = isDestructive ? Color.red : (tint ?? palette.accent)
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
        } label: {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isDestructive ? .red : (isSelected ? activeTint : .secondary))
                        .frame(width: 15, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isDestructive ? .red : .primary)
                            .lineLimit(1)

                        if let badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(badgeTint)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(badgeTint.opacity(0.14), in: Capsule())
                                .lineLimit(1)
                        }
                    }

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(activeTint)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, subtitle == nil ? 6.5 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? activeTint.opacity(palette.isDark ? 0.18 : 0.10) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
