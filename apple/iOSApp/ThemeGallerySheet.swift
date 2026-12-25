import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ThemeGallerySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.appUITheme) private var uiTheme

    @AppStorage(ThemeStorageKeys.visualTheme) private var visualThemeRaw = AppVisualTheme.classic.rawValue
    @AppStorage(ThemeStorageKeys.appearanceMode) private var appearanceModeRaw = AppAppearanceMode.system.rawValue
    @AppStorage(ThemeStorageKeys.ambientEffectsEnabled) private var ambientEffectsEnabled = true
    @AppStorage(ThemeStorageKeys.userBubbleStyle) private var userBubbleRaw = ChatBubbleStyle.classic.rawValue
    @AppStorage(ThemeStorageKeys.assistantBubbleStyle) private var assistantBubbleRaw = ChatBubbleStyle.classic.rawValue

    @Bindable var bgStore: ChatBackgroundStore

    @State private var activeSection: GallerySection = .themes
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showFileImporter = false
    @State private var pendingImportMode: ChatBackgroundMode = .transparentPNG

    enum GallerySection: String, CaseIterable, Identifiable {
        case themes = "全局主题"
        case background = "对话背景"
        var id: String { rawValue }
    }

    private var visualTheme: AppVisualTheme {
        AppVisualTheme(rawValue: visualThemeRaw) ?? .classic
    }

    private var appearanceMode: AppAppearanceMode {
        AppAppearanceMode(rawValue: appearanceModeRaw) ?? .system
    }

    private var effectiveColorScheme: ColorScheme {
        appearanceMode.colorScheme ?? systemColorScheme
    }

    private var palette: ThemePalette {
        ThemePalette.resolve(theme: uiTheme, visualTheme: visualTheme, colorScheme: effectiveColorScheme)
    }

    private var userBubbleStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: userBubbleRaw) ?? .classic
    }

    private var assistantBubbleStyle: ChatBubbleStyle {
        ChatBubbleStyle(rawValue: assistantBubbleRaw) ?? .classic
    }

    private let sceneChoices: [AppVisualTheme] = [
        .winterFrost, .animeSky, .sakuraBreeze, .starryGalaxy, .pixelRetro, .cyberNeon, .matchaCozy
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                livePreviewCard
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 12)

                Picker("编辑区域", selection: $activeSection) {
                    ForEach(GallerySection.allCases) { section in
                        Text(section.rawValue).tag(section)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

                ScrollView {
                    if activeSection == .themes {
                        themesTabContent
                    } else {
                        backgroundTabContent
                    }
                }
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("主题与对话背景")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                let targetMode = pendingImportMode
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        await MainActor.run {
                            bgStore.importImageData(data, switchTo: targetMode)
                            selectedPhotoItem = nil
                        }
                    } else {
                        await MainActor.run {
                            bgStore.lastImportError = "无法读取相册图片，请重试。"
                            selectedPhotoItem = nil
                        }
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.png, .image],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        bgStore.importFromFileURL(url, switchTo: pendingImportMode)
                    }
                case .failure(let error):
                    bgStore.lastImportError = "选择文件失败：\(error.localizedDescription)"
                }
            }
        }
        .preferredColorScheme(appearanceMode.colorScheme)
    }

    // MARK: - Live Chat Mini Preview

    private var livePreviewCard: some View {
        ZStack {
            ChatBackgroundView(
                palette: palette,
                config: bgStore.config,
                customImage: bgStore.customImage,
                isPreview: true
            )

            VStack(spacing: 10) {
                HStack {
                    Text("\(visualTheme.emoji) \(visualTheme.title)")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                    Spacer()
                    Text(bgStore.config.mode.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                }

                Spacer(minLength: 2)

                HStack {
                    Spacer(minLength: 48)
                    StyledChatBubble(style: userBubbleStyle, role: .user, palette: palette, isCompactPreview: true) { appearance in
                        Text("看看这套全局主题和对话背景！")
                            .font(.caption)
                            .foregroundStyle(appearance.ink.primary)
                    }
                }

                HStack {
                    StyledChatBubble(style: assistantBubbleStyle, role: .assistant, palette: palette, isCompactPreview: true) { appearance in
                        Text("透明 PNG 主体与毛玻璃气泡都能清晰融合 ✨")
                            .font(.caption)
                            .foregroundStyle(appearance.ink.primary)
                    }
                    Spacer(minLength: 44)
                }
            }
            .padding(12)
        }
        .frame(height: 190)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
        .shadow(color: palette.shadow, radius: 8, y: 3)
    }

    // MARK: - Tab 1: Global Themes

    private var themesTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(AppVisualTheme.allCases) { theme in
                    themeOptionCard(theme)
                }
            }

            VStack(spacing: 0) {
                Toggle(isOn: $ambientEffectsEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("氛围粒子动效")
                            .font(.subheadline.weight(.semibold))
                        Text("冬日飘雪、樱花花瓣、星河繁星等轻量动态氛围")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .tint(palette.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
            .background(palette.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(palette.border, lineWidth: 0.8))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 28)
    }

    private func themeOptionCard(_ theme: AppVisualTheme) -> some View {
        let isSelected = visualTheme == theme
        let p = ThemePalette.resolve(theme: uiTheme, visualTheme: theme, colorScheme: effectiveColorScheme)

        return Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.snappy(duration: 0.22)) {
                visualThemeRaw = theme.rawValue
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    Group {
                        if let asset = theme.bundledWallpaperAsset {
                            Image(asset)
                                .resizable()
                                .scaledToFill()
                        } else if theme.hasProceduralScene {
                            ProceduralThemeSceneView(visualTheme: theme, palette: p)
                        } else {
                            LinearGradient(
                                colors: [p.gradientTop, p.gradientMid, p.gradientBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }
                    }
                    .frame(height: 68)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 4) {
                            Circle().fill(p.accent).frame(width: 8, height: 8)
                            RoundedRectangle(cornerRadius: 3).fill(p.card).frame(width: 28, height: 7)
                        }
                        .padding(6)
                    }

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white, p.accent)
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(theme.emoji) \(theme.title)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(theme.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 4)
            }
            .padding(8)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(isSelected ? p.accent : palette.border, lineWidth: isSelected ? 2 : 0.8)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Chat Background

    private var backgroundTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Mode selector
            VStack(alignment: .leading, spacing: 10) {
                Text("背景模式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(ChatBackgroundMode.allCases) { mode in
                        let selected = bgStore.config.mode == mode
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            withAnimation(.snappy(duration: 0.2)) {
                                bgStore.config.mode = mode
                            }
                        } label: {
                            VStack(spacing: 5) {
                                Image(systemName: mode.icon)
                                    .font(.system(size: 14, weight: .semibold))
                                Text(mode.title)
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .foregroundStyle(selected ? palette.accent : .primary)
                            .background(selected ? palette.accentSoft : palette.elevated, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(selected ? palette.accent : palette.border, lineWidth: selected ? 1.4 : 0.6)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(14)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.8))

            // Built-in Scene Picker
            if bgStore.config.mode == .builtinScene {
                VStack(alignment: .leading, spacing: 10) {
                    Text("选择内置壁纸（可与全局主题自由混搭）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(sceneChoices) { scene in
                                let selected = bgStore.config.builtinTheme == scene
                                let p = ThemePalette.resolve(theme: uiTheme, visualTheme: scene, colorScheme: effectiveColorScheme)
                                Button {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    bgStore.config.builtinThemeRaw = scene.rawValue
                                } label: {
                                    VStack(spacing: 5) {
                                        Group {
                                            if let asset = scene.bundledWallpaperAsset {
                                                Image(asset).resizable().scaledToFill()
                                            } else if scene.hasProceduralScene {
                                                ProceduralThemeSceneView(visualTheme: scene, palette: p)
                                            } else {
                                                LinearGradient(colors: [p.gradientTop, p.gradientBottom], startPoint: .top, endPoint: .bottom)
                                            }
                                        }
                                        .frame(width: 72, height: 96)
                                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(selected ? palette.accent : palette.border, lineWidth: selected ? 2.2 : 0.8)
                                        )
                                        Text(scene.title)
                                            .font(.caption2.weight(selected ? .semibold : .medium))
                                            .foregroundStyle(selected ? palette.accent : .secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(14)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.8))
            }

            // Custom Image / Transparent PNG Picker & Controls
            if bgStore.config.mode == .transparentPNG || bgStore.config.mode == .customImage {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(bgStore.config.mode == .transparentPNG ? "透明 PNG 主体贴图" : "自定义图片壁纸")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        if bgStore.customImage != nil {
                            Button("移除图片", role: .destructive) {
                                bgStore.clearCustomImage()
                            }
                            .font(.caption.weight(.semibold))
                        }
                    }

                    Text(
                        bgStore.config.mode == .transparentPNG
                            ? "原样保留 PNG 透明通道，只显示人物/萌宠主体；底层底色自动跟随当前全局主题（浅色/暗黑无缝联动）。"
                            : "铺满整个对话页面作为壁纸，建议配合下方模糊度与蒙版浓度滑块保护文字清晰度。"
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                            Label("从相册选取", systemImage: "photo.on.rectangle")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .simultaneousGesture(TapGesture().onEnded {
                            pendingImportMode = bgStore.config.mode
                        })

                        Button {
                            pendingImportMode = bgStore.config.mode
                            showFileImporter = true
                        } label: {
                            Label("从文件导入 PNG", systemImage: "folder")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(palette.border, lineWidth: 0.8))
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                    }

                    if let err = bgStore.lastImportError {
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }

                    if bgStore.config.mode == .transparentPNG {
                        Divider().overlay(palette.hairline)

                        VStack(alignment: .leading, spacing: 8) {
                            Text("主体位置")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Picker("主体位置", selection: $bgStore.config.subjectAlignment) {
                                ForEach(ChatSubjectAlignment.allCases) { align in
                                    Text(align.title).tag(align)
                                }
                            }
                            .pickerStyle(.segmented)
                        }

                        sliderRow(
                            title: "主体缩放",
                            valueText: "\(Int(bgStore.config.subjectScale * 100))%",
                            value: $bgStore.config.subjectScale,
                            range: 0.35...1.25
                        )

                        sliderRow(
                            title: "主体不透明度",
                            valueText: "\(Int(bgStore.config.subjectOpacity * 100))%",
                            value: $bgStore.config.subjectOpacity,
                            range: 0.15...1.0
                        )
                    }
                }
                .padding(14)
                .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.8))
            }

            // Readability sliders (Blur & Scrim)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("可读性调节")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("恢复默认") {
                        bgStore.resetDefaults()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(palette.accent)
                }

                sliderRow(
                    title: "背景模糊",
                    valueText: "\(Int(bgStore.config.blurRadius))px",
                    value: $bgStore.config.blurRadius,
                    range: 0...16
                )

                sliderRow(
                    title: "柔光蒙版",
                    valueText: "\(Int(bgStore.config.scrimOpacity * 100))%",
                    value: $bgStore.config.scrimOpacity,
                    range: 0...0.75
                )
            }
            .padding(14)
            .background(palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(palette.border, lineWidth: 0.8))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 28)
    }

    private func sliderRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(valueText)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
            }
            Slider(value: value, in: range)
                .tint(palette.accent)
        }
    }
}
