import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers

// MARK: - Chat Background Configuration

enum ChatBackgroundMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case followTheme
    case builtinScene
    case transparentPNG
    case gradient
    case pattern
    case customImage

    var id: String { rawValue }

    var title: String {
        switch self {
        case .followTheme: "跟随主题"
        case .builtinScene: "内置壁纸"
        case .transparentPNG: "透明 PNG 主体"
        case .gradient: "氛围渐变"
        case .pattern: "纹理底纹"
        case .customImage: "自定义壁纸"
        }
    }

    var icon: String {
        switch self {
        case .followTheme: "sparkles"
        case .builtinScene: "photo.on.rectangle.angled"
        case .transparentPNG: "person.crop.rectangle.stack"
        case .gradient: "circle.hexagongrid.fill"
        case .pattern: "squareshape.split.3x3"
        case .customImage: "photo.fill"
        }
    }
}

enum ChatSubjectAlignment: String, CaseIterable, Identifiable, Codable, Sendable {
    case bottomTrailing
    case bottomCenter
    case center
    case bottomLeading

    var id: String { rawValue }

    var title: String {
        switch self {
        case .bottomTrailing: "右下角"
        case .bottomCenter: "底部居中"
        case .center: "正居中"
        case .bottomLeading: "左下角"
        }
    }

    var swiftUIAlignment: Alignment {
        switch self {
        case .bottomTrailing: .bottomTrailing
        case .bottomCenter: .bottom
        case .center: .center
        case .bottomLeading: .bottomLeading
        }
    }
}

struct ChatBackgroundConfig: Codable, Equatable, Sendable {
    var mode: ChatBackgroundMode = .followTheme
    var builtinThemeRaw: String = AppVisualTheme.winterFrost.rawValue
    var blurRadius: Double = 2.0
    var scrimOpacity: Double = 0.22
    var subjectAlignment: ChatSubjectAlignment = .bottomTrailing
    var subjectScale: Double = 0.68
    var subjectOpacity: Double = 0.74
    var hasCustomImage: Bool = false

    var builtinTheme: AppVisualTheme {
        AppVisualTheme(rawValue: builtinThemeRaw) ?? .winterFrost
    }
}

// MARK: - Observable Store with Lossless PNG Persistence

@Observable
@MainActor
final class ChatBackgroundStore {
    static let shared = ChatBackgroundStore()

    var config: ChatBackgroundConfig {
        didSet { persistConfig() }
    }

    private(set) var customImage: UIImage?
    var lastImportError: String?

    private static let configDefaultsKey = "chatBackgroundConfigV1"
    private static let imageFilename = "custom_chat_background.png"

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.configDefaultsKey),
           let decoded = try? JSONDecoder().decode(ChatBackgroundConfig.self, from: data) {
            self.config = decoded
        } else {
            self.config = ChatBackgroundConfig()
        }
        self.customImage = Self.loadSavedImage()
        if self.customImage == nil && self.config.hasCustomImage {
            self.config.hasCustomImage = false
        }
    }

    private static var storageDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = docs.appendingPathComponent("chat_backgrounds", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var savedImageURL: URL {
        storageDirectory.appendingPathComponent(imageFilename)
    }

    private static func loadSavedImage() -> UIImage? {
        guard let data = try? Data(contentsOf: savedImageURL) else { return nil }
        return UIImage(data: data)
    }

    private func persistConfig() {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: Self.configDefaultsKey)
        }
    }

    /// Saves raw image data while preserving full PNG/WebP transparency (alpha channel).
    /// Downscales only if extremely huge (>2400px) using alpha-preserving UIGraphicsImageRenderer.
    func importImageData(_ rawData: Data, switchTo mode: ChatBackgroundMode) {
        lastImportError = nil
        guard let decoded = UIImage(data: rawData) else {
            lastImportError = "无法解析所选图片，请重试或换一张 PNG/JPG 图片。"
            return
        }

        let maxDim: CGFloat = 2200
        let finalImage: UIImage
        let pixelW = decoded.size.width * decoded.scale
        let pixelH = decoded.size.height * decoded.scale

        if max(pixelW, pixelH) > maxDim {
            let ratio = maxDim / max(pixelW, pixelH)
            let newSize = CGSize(width: floor(pixelW * ratio), height: floor(pixelH * ratio))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false // CRITICAL: preserve transparent PNG alpha channel
            let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
            finalImage = renderer.image { _ in
                decoded.draw(in: CGRect(origin: .zero, size: newSize))
            }
        } else {
            finalImage = decoded
        }

        guard let pngData = finalImage.pngData() else {
            lastImportError = "图片编码失败，请重试。"
            return
        }

        do {
            try pngData.write(to: Self.savedImageURL, options: .atomic)
            self.customImage = finalImage
            self.config.hasCustomImage = true
            self.config.mode = mode
        } catch {
            lastImportError = "保存背景图片失败：\(error.localizedDescription)"
        }
    }

    func importFromFileURL(_ url: URL, switchTo mode: ChatBackgroundMode) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            importImageData(data, switchTo: mode)
        } catch {
            lastImportError = "读取文件失败：\(error.localizedDescription)"
        }
    }

    func clearCustomImage() {
        try? FileManager.default.removeItem(at: Self.savedImageURL)
        customImage = nil
        config.hasCustomImage = false
        if config.mode == .customImage || config.mode == .transparentPNG {
            config.mode = .followTheme
        }
    }

    func resetDefaults() {
        let keepHasImg = customImage != nil
        config = ChatBackgroundConfig(hasCustomImage: keepHasImg)
    }
}

// MARK: - Ambient Particle Atmosphere (Snow / Sakura / Stars / Pixel / Rain)

struct ThemeAmbientEffectView: View {
    let effect: ThemeAmbientEffect
    let isDark: Bool
    var reducedCount: Bool = false

    var body: some View {
        if effect == .none {
            EmptyView()
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: false)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                Canvas { context, size in
                    guard size.width > 10, size.height > 10 else { return }
                    let count = reducedCount ? 12 : 22

                    switch effect {
                    case .none:
                        break

                    case .snow:
                        for i in 0..<count {
                            let seed = Double(i) * 1.6180339
                            let speed = 18.0 + (seed.truncatingRemainder(dividingBy: 1.0)) * 22.0
                            let y = ((t * speed) + Double(i) * 47.0).truncatingRemainder(dividingBy: Double(size.height + 24)) - 12
                            let baseX = (Double(i) * 0.6180339).truncatingRemainder(dividingBy: 1.0) * Double(size.width)
                            let drift = sin(t * 0.9 + Double(i)) * 16.0
                            let x = (baseX + drift + Double(size.width)).truncatingRemainder(dividingBy: Double(size.width))
                            let r = 2.0 + Double(i % 3) * 1.1
                            let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
                            context.fill(
                                Path(ellipseIn: rect),
                                with: .color((isDark ? Color.white : Color(red: 0.72, green: 0.87, blue: 1.0)).opacity(isDark ? 0.55 : 0.75))
                            )
                        }

                    case .sakura:
                        for i in 0..<count {
                            let speed = 16.0 + Double(i % 5) * 4.5
                            let y = ((t * speed) + Double(i) * 53.0).truncatingRemainder(dividingBy: Double(size.height + 28)) - 14
                            let baseX = (Double(i) * 0.754877).truncatingRemainder(dividingBy: 1.0) * Double(size.width)
                            let drift = sin(t * 0.8 + Double(i) * 1.3) * 26.0
                            let x = (baseX + drift + Double(size.width)).truncatingRemainder(dividingBy: Double(size.width))
                            let w = 6.5 + Double(i % 3) * 1.8
                            let h = w * 0.62
                            var ctx = context
                            ctx.translateBy(x: x, y: y)
                            ctx.rotate(by: .radians(t * 0.7 + Double(i)))
                            let petal = Path(ellipseIn: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
                            ctx.fill(petal, with: .color(Color(red: 1.0, green: 0.72, blue: 0.83).opacity(isDark ? 0.48 : 0.72)))
                        }

                    case .sparkle, .galaxy:
                        let starCount = effect == .galaxy ? (reducedCount ? 18 : 34) : count
                        for i in 0..<starCount {
                            let x = ((Double(i) * 0.6180339 + 0.13).truncatingRemainder(dividingBy: 1.0)) * Double(size.width)
                            let y = ((Double(i) * 0.3819660 + 0.07).truncatingRemainder(dividingBy: 1.0)) * Double(size.height * 0.85)
                            let pulse = (sin(t * (1.4 + Double(i % 4) * 0.45) + Double(i) * 1.7) + 1.0) * 0.5
                            let r = (effect == .galaxy ? 1.2 : 1.8) + Double(i % 3) * 0.65
                            let alpha = 0.18 + pulse * (isDark ? 0.72 : 0.48)
                            let color: Color = (i % 5 == 0)
                                ? Color(red: 0.70, green: 0.94, blue: 1.0)
                                : Color(red: 1.0, green: 0.97, blue: 0.85)
                            context.fill(
                                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                                with: .color(color.opacity(alpha))
                            )
                        }

                    case .pixel:
                        let pCount = reducedCount ? 10 : 18
                        for i in 0..<pCount {
                            let x = floor(((Double(i) * 0.6180339 + 0.09).truncatingRemainder(dividingBy: 1.0)) * Double(size.width) / 4.0) * 4.0
                            let y = floor(((Double(i) * 0.3819660 + 0.05).truncatingRemainder(dividingBy: 1.0)) * Double(size.height * 0.78) / 4.0) * 4.0
                            let step = floor(((sin(t * 2.2 + Double(i) * 1.9) + 1.0) * 0.5) * 3.0) / 3.0
                            let s: Double = (i % 3 == 0) ? 4.0 : 3.0
                            let tint = (i % 2 == 0)
                                ? Color(red: 1.0, green: 0.93, blue: 0.65)
                                : Color(red: 0.68, green: 0.74, blue: 1.0)
                            context.fill(
                                Path(CGRect(x: x, y: y, width: s, height: s)),
                                with: .color(tint.opacity(0.20 + step * 0.55))
                            )
                        }

                    case .rain:
                        for i in 0..<count {
                            let speed = 260.0 + Double(i % 5) * 55.0
                            let y = ((t * speed) + Double(i) * 89.0).truncatingRemainder(dividingBy: Double(size.height + 60)) - 30
                            let x = ((Double(i) * 0.6180339).truncatingRemainder(dividingBy: 1.0)) * Double(size.width)
                            let len = 14.0 + Double(i % 3) * 8.0
                            var path = Path()
                            path.move(to: CGPoint(x: x, y: y))
                            path.addLine(to: CGPoint(x: x - 2, y: y + len))
                            let tint = (i % 4 == 0)
                                ? Color(red: 1.0, green: 0.25, blue: 0.58)
                                : Color(red: 0.13, green: 0.83, blue: 0.93)
                            context.stroke(path, with: .color(tint.opacity(isDark ? 0.28 : 0.18)), lineWidth: 1.2)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Native Procedural Scenes (Starry Galaxy & 16-bit Pixel Retro)

struct ProceduralThemeSceneView: View {
    let visualTheme: AppVisualTheme
    let palette: ThemePalette

    var body: some View {
        switch visualTheme {
        case .starryGalaxy:
            GeometryReader { geo in
                ZStack {
                    LinearGradient(
                        colors: palette.isDark
                            ? [Color(red: 0.024, green: 0.031, blue: 0.102), Color(red: 0.075, green: 0.071, blue: 0.231), Color(red: 0.043, green: 0.094, blue: 0.196)]
                            : [Color(red: 0.878, green: 0.855, blue: 0.996), Color(red: 0.945, green: 0.933, blue: 0.992), Color(red: 0.847, green: 0.961, blue: 0.961)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    RadialGradient(
                        colors: [Color(red: 0.62, green: 0.42, blue: 1.0).opacity(palette.isDark ? 0.34 : 0.22), .clear],
                        center: UnitPoint(x: 0.78, y: 0.20),
                        startRadius: 10,
                        endRadius: geo.size.width * 0.85
                    )

                    RadialGradient(
                        colors: [Color(red: 0.22, green: 0.91, blue: 0.83).opacity(palette.isDark ? 0.24 : 0.18), .clear],
                        center: UnitPoint(x: 0.22, y: 0.78),
                        startRadius: 10,
                        endRadius: geo.size.width * 0.80
                    )

                    // Diagonal Milky Way ribbon
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.34, green: 0.89, blue: 0.84).opacity(palette.isDark ? 0.14 : 0.10),
                                    Color(red: 0.76, green: 0.56, blue: 1.0).opacity(palette.isDark ? 0.20 : 0.14),
                                    Color(red: 1.0, green: 0.92, blue: 0.74).opacity(palette.isDark ? 0.12 : 0.08)
                                ],
                                startPoint: .bottomLeading,
                                endPoint: .topTrailing
                            )
                        )
                        .frame(width: geo.size.width * 1.6, height: geo.size.height * 0.28)
                        .rotationEffect(.degrees(-46))
                        .blur(radius: 26)
                }
            }

        case .pixelRetro:
            Canvas { context, size in
                let w = size.width
                let h = size.height
                let skyColors: [Color] = palette.isDark
                    ? [Color(red: 0.11, green: 0.11, blue: 0.24), Color(red: 0.19, green: 0.16, blue: 0.36), Color(red: 0.31, green: 0.20, blue: 0.35), Color(red: 0.42, green: 0.25, blue: 0.34)]
                    : [Color(red: 0.42, green: 0.46, blue: 0.80), Color(red: 0.62, green: 0.66, blue: 0.91), Color(red: 0.85, green: 0.71, blue: 0.86), Color(red: 1.0, green: 0.84, blue: 0.74)]

                let bands = 16
                let bandH = ceil(h / CGFloat(bands))
                for i in 0..<bands {
                    let progress = Double(i) / Double(bands - 1)
                    let idx = min(skyColors.count - 2, Int(progress * Double(skyColors.count - 1)))
                    let localT = progress * Double(skyColors.count - 1) - Double(idx)
                    let c = skyColors[localT > 0.5 ? idx + 1 : idx]
                    context.fill(Path(CGRect(x: 0, y: CGFloat(i) * bandH, width: w, height: bandH + 1)), with: .color(c))
                }

                let px: CGFloat = max(4, floor(w / 48))

                // Pixel Moon (top right)
                let mx = floor(w * 0.74 / px) * px
                let my = floor(h * 0.16 / px) * px
                let moonColor = Color(red: 1.0, green: 0.95, blue: 0.68)
                for (dx, dy, bw, bh) in [(1, 0, 3, 1), (0, 1, 2, 1), (0, 2, 2, 2), (1, 4, 3, 1)] {
                    context.fill(
                        Path(CGRect(x: mx + CGFloat(dx) * px, y: my + CGFloat(dy) * px, width: CGFloat(bw) * px, height: CGFloat(bh) * px)),
                        with: .color(moonColor)
                    )
                }

                // Pixel Clouds near lower third
                let cloudColor = Color.white.opacity(palette.isDark ? 0.22 : 0.72)
                let cloudY1 = floor(h * 0.74 / px) * px
                context.fill(Path(CGRect(x: px * 3, y: cloudY1, width: px * 11, height: px * 2)), with: .color(cloudColor))
                context.fill(Path(CGRect(x: px * 5, y: cloudY1 - px * 2, width: px * 6, height: px * 2)), with: .color(cloudColor))
                let cloudY2 = floor(h * 0.69 / px) * px
                context.fill(Path(CGRect(x: w - px * 16, y: cloudY2, width: px * 13, height: px * 2)), with: .color(cloudColor))
                context.fill(Path(CGRect(x: w - px * 13, y: cloudY2 - px * 2, width: px * 7, height: px * 2)), with: .color(cloudColor))

                // Distant Pixel Rooftop Silhouette at bottom
                let roofColor = palette.isDark ? Color(red: 0.08, green: 0.08, blue: 0.16) : Color(red: 0.21, green: 0.19, blue: 0.36)
                let baseY = h - px * 5
                context.fill(Path(CGRect(x: 0, y: baseY, width: w, height: px * 6)), with: .color(roofColor))
                context.fill(Path(CGRect(x: px * 2, y: baseY - px * 4, width: px * 7, height: px * 4)), with: .color(roofColor))
                context.fill(Path(CGRect(x: px * 22, y: baseY - px * 6, width: px * 8, height: px * 6)), with: .color(roofColor))
                context.fill(Path(CGRect(x: w - px * 10, y: baseY - px * 3, width: px * 8, height: px * 3)), with: .color(roofColor))

                // Warm pixel windows
                let winColor = Color(red: 1.0, green: 0.85, blue: 0.49)
                for (wx, wy) in [(px * 4, baseY - px * 3), (px * 6, baseY - px * 3), (px * 24, baseY - px * 4), (px * 27, baseY - px * 4), (w - px * 8, baseY - px * 2)] {
                    context.fill(Path(CGRect(x: wx, y: wy, width: px, height: px)), with: .color(winColor))
                }
            }

        default:
            LinearGradient(
                colors: [palette.gradientTop, palette.gradientMid, palette.gradientBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }
}

// MARK: - Subtle Pattern Backdrop

struct ThemePatternBackdrop: View {
    let palette: ThemePalette

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(palette.canvas))
            let isGrid = palette.visualTheme == .pixelRetro || palette.visualTheme == .matchaCozy || palette.visualTheme == .cyberNeon
            let step: CGFloat = palette.visualTheme == .pixelRetro ? 14 : 20

            if isGrid {
                var path = Path()
                var x: CGFloat = 0
                while x <= size.width {
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                    x += step
                }
                var y: CGFloat = 0
                while y <= size.height {
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                    y += step
                }
                context.stroke(path, with: .color(palette.patternTint), lineWidth: 0.8)
            } else {
                var y: CGFloat = step * 0.5
                while y < size.height {
                    var x: CGFloat = step * 0.5
                    while x < size.width {
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)),
                            with: .color(palette.patternTint)
                        )
                        x += step
                    }
                    y += step
                }
            }
        }
    }
}

// MARK: - Global Screen Backdrop (Lists / Approvals / Settings)

struct ThemeCanvasBackdrop: View {
    let palette: ThemePalette
    @Environment(\.ambientEffectsEnabled) private var ambientEffectsEnabled

    var body: some View {
        ZStack(alignment: .top) {
            palette.canvas

            if palette.visualTheme != .classic {
                RadialGradient(
                    colors: [palette.headerGlow, .clear],
                    center: .top,
                    startRadius: 10,
                    endRadius: 340
                )
                .frame(height: 320)
                .allowsHitTesting(false)
            }

            if ambientEffectsEnabled && palette.visualTheme.ambientEffect != .none {
                ThemeAmbientEffectView(
                    effect: palette.visualTheme.ambientEffect,
                    isDark: palette.isDark,
                    reducedCount: true
                )
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Chat Detail Background View (Wallpapers + Transparent PNG Subject + Blur/Scrim)

struct ChatBackgroundView: View {
    let palette: ThemePalette
    let config: ChatBackgroundConfig
    let customImage: UIImage?
    @Environment(\.ambientEffectsEnabled) private var ambientEffectsEnabled
    var isPreview: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                baseLayer(size: geo.size)

                if config.mode == .transparentPNG {
                    transparentSubjectLayer(size: geo.size)
                }

                // Scrim for guaranteed Markdown & code readability
                if needsScrim {
                    palette.canvas.opacity(scrimStrength)
                }

                if ambientEffectsEnabled && palette.visualTheme.ambientEffect != .none {
                    ThemeAmbientEffectView(
                        effect: palette.visualTheme.ambientEffect,
                        isDark: palette.isDark,
                        reducedCount: isPreview
                    )
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }

    private var needsScrim: Bool {
        switch config.mode {
        case .followTheme:
            return palette.visualTheme.bundledWallpaperAsset != nil || palette.visualTheme.hasProceduralScene
        case .builtinScene, .customImage, .transparentPNG:
            return true
        case .gradient, .pattern:
            return false
        }
    }

    private var scrimStrength: Double {
        if config.mode == .transparentPNG {
            return config.scrimOpacity * 0.45
        }
        return config.scrimOpacity
    }

    @ViewBuilder
    private func baseLayer(size: CGSize) -> some View {
        switch config.mode {
        case .followTheme:
            sceneOrGradient(for: palette.visualTheme, size: size)

        case .builtinScene:
            let scenePalette = ThemePalette.resolve(
                theme: palette.theme,
                visualTheme: config.builtinTheme,
                colorScheme: palette.isDark ? .dark : .light
            )
            sceneOrGradient(for: config.builtinTheme, size: size, overridePalette: scenePalette)

        case .transparentPNG:
            // Base canvas seamlessly follows active global visual theme
            LinearGradient(
                colors: [palette.gradientTop, palette.gradientMid, palette.gradientBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        case .gradient:
            LinearGradient(
                colors: [palette.gradientTop, palette.gradientMid, palette.gradientBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        case .pattern:
            ThemePatternBackdrop(palette: palette)

        case .customImage:
            if let customImage {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
                    .blur(radius: config.blurRadius)
                    .clipped()
            } else {
                LinearGradient(
                    colors: [palette.gradientTop, palette.gradientMid, palette.gradientBottom],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    @ViewBuilder
    private func sceneOrGradient(
        for visualTheme: AppVisualTheme,
        size: CGSize,
        overridePalette: ThemePalette? = nil
    ) -> some View {
        let activePalette = overridePalette ?? palette
        if let asset = visualTheme.bundledWallpaperAsset {
            Image(asset)
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: size.height)
                .blur(radius: config.blurRadius)
                .clipped()
        } else if visualTheme.hasProceduralScene {
            ProceduralThemeSceneView(visualTheme: visualTheme, palette: activePalette)
                .blur(radius: config.blurRadius * 0.6)
        } else if visualTheme == .classic {
            palette.canvas
        } else {
            LinearGradient(
                colors: [activePalette.gradientTop, activePalette.gradientMid, activePalette.gradientBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    @ViewBuilder
    private func transparentSubjectLayer(size: CGSize) -> some View {
        let safeTop: CGFloat = isPreview ? 12 : 96
        let safeBottom: CGFloat = isPreview ? 12 : 96
        let boxWidth = size.width * CGFloat(config.subjectScale)
        let boxHeight = max(80, size.height - safeTop - safeBottom) * CGFloat(min(1.0, config.subjectScale + 0.15))

        ZStack(alignment: config.subjectAlignment.swiftUIAlignment) {
            Color.clear
            if let customImage {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: boxWidth, maxHeight: boxHeight, alignment: config.subjectAlignment.swiftUIAlignment)
                    .opacity(config.subjectOpacity)
                    .blur(radius: config.blurRadius * 0.3)
                    .shadow(color: Color.black.opacity(0.14), radius: 12, y: 6)
                    .padding(.horizontal, 12)
            } else {
                // Friendly subtle placeholder silhouette when user hasn't picked a PNG yet
                VStack(spacing: 6) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: isPreview ? 26 : 36, weight: .light))
                    if isPreview {
                        Text("选择透明 PNG 主体")
                            .font(.caption2.weight(.medium))
                    }
                }
                .foregroundStyle(palette.accent.opacity(0.45))
                .padding(18)
            }
        }
        .padding(.top, safeTop)
        .padding(.bottom, safeBottom)
    }
}
