import SwiftUI

// MARK: - Chat Bubble Customization Gallery ("个性装扮 · 气泡")

struct ChatBubbleGallerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appUITheme) private var uiTheme
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage(ThemeStorageKeys.userBubbleStyle) private var userBubbleRaw = ChatBubbleStyle.classic.rawValue
    @AppStorage(ThemeStorageKeys.assistantBubbleStyle) private var assistantBubbleRaw = ChatBubbleStyle.classic.rawValue

    @State private var editingRole: ChatBubbleRole = .user
    @State private var selectedCategory: ChatBubbleCategory = .all

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: colorScheme)
    }

    private var userStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: userBubbleRaw) ?? .classic
    }

    private var assistantStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: assistantBubbleRaw) ?? .classic
    }

    private var currentStyleForRole: ChatBubbleStyle {
        editingRole == .user ? userStyle : assistantStyle
    }

    private var filteredStyles: [ChatBubbleStyle] {
        ChatBubbleStyle.allCases.filter { $0.matches(selectedCategory) }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    livePreviewCard
                    roleSwitcherBar
                    categoryFilterBar
                    bubbleGrid
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 28)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("聊天气泡装扮")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if userStyle != .classic || assistantStyle != .classic {
                        Button("恢复默认") {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.snappy(duration: 0.24)) {
                                userBubbleRaw = ChatBubbleStyle.classic.rawValue
                                assistantBubbleRaw = ChatBubbleStyle.classic.rawValue
                            }
                        }
                        .font(.subheadline)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Live Two-Way Chat Preview

    private var livePreviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("聊天效果预览", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("点击气泡可切换编辑对象")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            VStack(spacing: 12) {
                // Assistant sample bubble
                HStack {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            editingRole = .assistant
                        }
                    } label: {
                        StyledChatBubble(style: assistantStyle, role: .assistant, palette: palette) { appearance in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("今天想换哪一款可爱气泡一起聊天呀 ✨")
                                    .font(.system(size: 13))
                                    .foregroundStyle(appearance.ink.primary)
                                    .multilineTextAlignment(.leading)
                                HStack(spacing: 4) {
                                    Text("AI · \(assistantStyle.title)")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(appearance.ink.secondary)
                                    if editingRole == .assistant {
                                        Text("编辑中")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.accent, in: Capsule())
                                    }
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 28)
                }

                // User sample bubble
                HStack {
                    Spacer(minLength: 28)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            editingRole = .user
                        }
                    } label: {
                        StyledChatBubble(style: userStyle, role: .user, palette: palette) { appearance in
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("这个气泡超萌！马上换上试试 🎀")
                                    .font(.system(size: 13))
                                    .foregroundStyle(appearance.ink.primary)
                                    .multilineTextAlignment(.trailing)
                                HStack(spacing: 4) {
                                    if editingRole == .user {
                                        Text("编辑中")
                                            .font(.system(size: 8.5, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(palette.accent, in: Capsule())
                                    }
                                    Text("我 · \(userStyle.title)")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(appearance.ink.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 4)
        }
        .padding(14)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.border, lineWidth: 0.8)
        )
        .shadow(color: palette.shadow, radius: 6, y: 2)
    }

    // MARK: - Role Switcher + Pair Sync

    private var roleSwitcherBar: some View {
        HStack(spacing: 10) {
            Picker("气泡归属", selection: $editingRole) {
                ForEach(ChatBubbleRole.allCases) { role in
                    Text(role.label).tag(role)
                }
            }
            .pickerStyle(.segmented)

            Button {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                withAnimation(.snappy(duration: 0.24)) {
                    let chosen = currentStyleForRole.rawValue
                    userBubbleRaw = chosen
                    assistantBubbleRaw = chosen
                }
            } label: {
                Label("双方同款", systemImage: "heart.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(palette.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("将当前气泡同时应用到我和 AI")
        }
    }

    // MARK: - Category Pills (QQ-style clean filter tabs)

    private var categoryFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ChatBubbleCategory.allCases) { category in
                    let active = selectedCategory == category
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedCategory = category
                        }
                    } label: {
                        Text(category.rawValue)
                            .font(.system(size: 13, weight: active ? .semibold : .medium))
                            .foregroundStyle(
                                active
                                    ? (palette.isDark ? Color.black : Color.white)
                                    : Color.primary.opacity(0.75)
                            )
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                active
                                    ? (palette.isDark ? Color.white : Color.primary)
                                    : palette.elevated,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 3-Column Card Grid

    private var bubbleGrid: some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(filteredStyles) { style in
                let isSelected = currentStyleForRole == style
                ChatBubbleOptionCard(
                    style: style,
                    role: editingRole,
                    isSelected: isSelected,
                    palette: palette
                ) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) {
                        if editingRole == .user {
                            userBubbleRaw = style.rawValue
                        } else {
                            assistantBubbleRaw = style.rawValue
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Individual 3-Column Bubble Option Card

private struct ChatBubbleOptionCard: View {
    let style: ChatBubbleStyle
    let role: ChatBubbleRole
    let isSelected: Bool
    let palette: ThemePalette
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 10) {
                ZStack {
                    Color.clear
                    StyledChatBubble(
                        style: style,
                        role: role,
                        palette: palette,
                        isCompactPreview: true
                    ) { appearance in
                        HStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(appearance.ink.primary.opacity(0.65))
                                .frame(width: 24, height: 3.5)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(appearance.ink.primary.opacity(0.35))
                                .frame(width: 12, height: 3.5)
                        }
                        .frame(width: 56, height: 22)
                    }
                }
                .frame(height: 68)
                .padding(.top, 8)

                VStack(spacing: 3) {
                    Text(style.title)
                        .font(.system(size: 12.5, weight: isSelected ? .bold : .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if isSelected {
                        Label("使用中", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.accent)
                    } else if let badge = style.badge {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(badge == "限定" ? Color.red : (badge == "至臻" ? Color.indigo : Color.orange))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                (badge == "限定" ? Color.red : (badge == "至臻" ? Color.indigo : Color.orange)).opacity(0.12),
                                in: Capsule()
                            )
                    } else {
                        Text("免费装扮")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.bottom, 10)
            }
            .frame(maxWidth: .infinity)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        isSelected ? palette.accent : palette.border,
                        lineWidth: isSelected ? 2 : 0.8
                    )
            )
            .shadow(color: isSelected ? palette.accent.opacity(0.18) : palette.shadow, radius: isSelected ? 8 : 4, y: 2)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(style.title)气泡\(isSelected ? "，当前使用中" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
