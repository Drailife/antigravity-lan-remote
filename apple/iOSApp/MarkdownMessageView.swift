import SwiftUI
import UIKit
import AntigravityRemoteShared

// MARK: - Lightweight Cached Markdown Renderer

private enum MarkdownBlock: Equatable, Identifiable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case code(id: Int, language: String?, content: String)
    case listItem(id: Int, marker: String, text: String)
    case quote(id: Int, text: String)
    case divider(id: Int)

    var id: Int {
        switch self {
        case let .heading(id, _, _),
             let .paragraph(id, _),
             let .code(id, _, _),
             let .listItem(id, _, _),
             let .quote(id, _),
             let .divider(id):
            return id
        }
    }
}

@MainActor
private final class MarkdownParseCache {
    static let shared = MarkdownParseCache()
    private var blocksCache: [Int: [MarkdownBlock]] = [:]
    private var inlineCache: [Int: AttributedString] = [:]
    private var previewCache: [Int: String] = [:]

    func preview(for text: String) -> String {
        let key = text.hashValue
        if let hit = previewCache[key] { return hit }
        let stripped = Self.computePreview(text)
        if previewCache.count > 300 { previewCache.removeAll(keepingCapacity: true) }
        previewCache[key] = stripped
        return stripped
    }

    private static func computePreview(_ source: String) -> String {
        let stripped = cleanMessageForCopy(source)
            .replacingOccurrences(of: #"\r\n|\n"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return "" }
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: stripped, options: opts) {
            return String(attr.characters)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return stripped
            .replacingOccurrences(of: #"[`*_#]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func blocks(for text: String) -> [MarkdownBlock] {
        let key = text.hashValue
        if let hit = blocksCache[key] { return hit }
        let parsed = Self.parseBlocks(text)
        if blocksCache.count > 200 { blocksCache.removeAll(keepingCapacity: true) }
        blocksCache[key] = parsed
        return parsed
    }

    func inline(for text: String) -> AttributedString {
        let key = text.hashValue
        if let hit = inlineCache[key] { return hit }
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        let attr = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        if inlineCache.count > 400 { inlineCache.removeAll(keepingCapacity: true) }
        inlineCache[key] = attr
        return attr
    }

    private static func parseBlocks(_ source: String) -> [MarkdownBlock] {
        // Strip local Markdown image links and mobile upload hints already rendered natively
        let cleaned = source
            .replacingOccurrences(
                of: #"!\[[^\]]*\]\((?:file://)?/[^)\s]+\.(?:png|jpe?g|webp|gif|heic)\)"#,
                with: "",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: #"\[用户从手机上传了\s*\d+\s*张图片[^\]]*\]"#,
                with: "",
                options: [.regularExpression]
            )
        let lines = cleaned.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [MarkdownBlock] = []
        var nextId = 0
        var i = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                result.append(.paragraph(id: nextId, text: joined))
                nextId += 1
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                result.append(.code(id: nextId, language: lang.isEmpty ? nil : lang, content: codeLines.joined(separator: "\n")))
                nextId += 1
                continue
            }

            // Blank line ends paragraph
            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                result.append(.divider(id: nextId))
                nextId += 1
                i += 1
                continue
            }

            // Heading (# .. ####)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }
                let level = hashes.count
                if level >= 1 && level <= 4 {
                    let rest = trimmed.dropFirst(level)
                    if rest.first == " " {
                        flushParagraph()
                        result.append(.heading(id: nextId, level: level, text: String(rest.dropFirst()).trimmingCharacters(in: .whitespaces)))
                        nextId += 1
                        i += 1
                        continue
                    }
                }
            }

            // Blockquote
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    if qt.hasPrefix("> ") {
                        quoteLines.append(String(qt.dropFirst(2)))
                        i += 1
                    } else if qt == ">" {
                        quoteLines.append("")
                        i += 1
                    } else {
                        break
                    }
                }
                result.append(.quote(id: nextId, text: quoteLines.joined(separator: "\n")))
                nextId += 1
                continue
            }

            // Unordered list item
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("• ") {
                flushParagraph()
                result.append(.listItem(id: nextId, marker: "•", text: String(trimmed.dropFirst(2))))
                nextId += 1
                i += 1
                continue
            }

            // Ordered list item (e.g. "1. foo")
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx > trimmed.startIndex,
               trimmed[trimmed.startIndex..<dotIdx].allSatisfy(\.isNumber) {
                let afterDot = trimmed.index(after: dotIdx)
                if afterDot < trimmed.endIndex && trimmed[afterDot] == " " {
                    flushParagraph()
                    let num = String(trimmed[trimmed.startIndex...dotIdx])
                    let body = String(trimmed[trimmed.index(after: afterDot)...])
                    result.append(.listItem(id: nextId, marker: num, text: body))
                    nextId += 1
                    i += 1
                    continue
                }
            }

            paragraphBuffer.append(line)
            i += 1
        }
        flushParagraph()
        return result
    }
}

struct MarkdownMessageView: View, @MainActor Equatable {
    let text: String
    let isUser: Bool

    static func == (lhs: MarkdownMessageView, rhs: MarkdownMessageView) -> Bool {
        lhs.text == rhs.text && lhs.isUser == rhs.isUser
    }

    var body: some View {
        let blocks = MarkdownParseCache.shared.blocks(for: text)
        VStack(alignment: .leading, spacing: 5) {
            ForEach(blocks) { block in
                switch block {
                case let .heading(_, level, headingText):
                    Text(MarkdownParseCache.shared.inline(for: headingText))
                        .font(headingFont(level))
                        .fontWeight(.bold)
                        .foregroundStyle(isUser ? Color.white : Color.primary)
                        .padding(.top, level == 1 ? 3 : 1)
                        .textSelection(.enabled)

                case let .paragraph(_, bodyText):
                    Text(MarkdownParseCache.shared.inline(for: bodyText))
                        .font(.system(size: 13.5))
                        .foregroundStyle(isUser ? Color.white : Color.primary)
                        .tint(isUser ? Color.white : Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                case let .listItem(_, marker, bodyText):
                    HStack(alignment: .top, spacing: 5) {
                        Text(marker)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(isUser ? Color.white.opacity(0.85) : Color.accentColor)
                            .frame(minWidth: marker == "•" ? 9 : 16, alignment: .leading)
                        Text(MarkdownParseCache.shared.inline(for: bodyText))
                            .font(.system(size: 13.5))
                            .foregroundStyle(isUser ? Color.white : Color.primary)
                            .tint(isUser ? Color.white : Color.accentColor)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                case let .quote(_, quoteText):
                    HStack(spacing: 7) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(isUser ? Color.white.opacity(0.6) : Color.accentColor.opacity(0.75))
                            .frame(width: 2.5)
                        Text(MarkdownParseCache.shared.inline(for: quoteText))
                            .font(.system(size: 13))
                            .foregroundStyle(isUser ? Color.white.opacity(0.9) : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2.5)
                    .padding(.horizontal, 6)
                    .background(
                        (isUser ? Color.white.opacity(0.1) : Color.secondary.opacity(0.08)),
                        in: RoundedRectangle(cornerRadius: 6)
                    )

                case let .code(_, language, content):
                    CodeBlockCard(language: language, content: content)

                case .divider:
                    Divider()
                        .overlay(isUser ? Color.white.opacity(0.25) : Color.secondary.opacity(0.25))
                        .padding(.vertical, 1)
                }
            }
        }
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .system(size: 15.5)
        case 2: .system(size: 14.5)
        default: .system(size: 13.5)
        }
    }
}

private struct CodeBlockCard: View {
    let language: String?
    let content: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text((language ?? "code").uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.65))
                Spacer()
                Button {
                    UIPasteboard.general.string = content
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(copied ? Color.green : Color.white.opacity(0.8))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.1), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(content)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(red: 0.92, green: 0.95, blue: 1.0))
                    .textSelection(.enabled)
                    .padding(9)
            }
        }
        .background(Color(red: 0.09, green: 0.10, blue: 0.13), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.1), lineWidth: 0.75)
        )
    }
}

// MARK: - Authenticated Image Thumbnails & Native Full-Screen Viewer

private struct SelectedMediaPreview: Identifiable {
    let id = UUID()
    let path: String
    let previewImage: UIImage
}

struct AuthenticatedImageGrid: View {
    let images: [TranscriptImage]
    let store: ApprovalStore
    var alignment: HorizontalAlignment = .leading
    @State private var selectedPreview: SelectedMediaPreview?

    private let gridColumns = [
        GridItem(.fixed(112), spacing: 6),
        GridItem(.fixed(112), spacing: 6),
    ]

    var body: some View {
        Group {
            if images.count == 1, let only = images.first {
                AuthenticatedImageThumbnail(
                    path: only.path,
                    store: store,
                    fixedTileSize: nil
                ) { uiImage in
                    selectedPreview = SelectedMediaPreview(path: only.path, previewImage: uiImage)
                }
            } else {
                LazyVGrid(columns: gridColumns, alignment: alignment, spacing: 6) {
                    ForEach(images) { img in
                        AuthenticatedImageThumbnail(
                            path: img.path,
                            store: store,
                            fixedTileSize: CGSize(width: 112, height: 112)
                        ) { uiImage in
                            selectedPreview = SelectedMediaPreview(path: img.path, previewImage: uiImage)
                        }
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .fullScreenCover(item: $selectedPreview) { item in
            FullScreenImageViewer(
                path: item.path,
                previewImage: item.previewImage,
                store: store
            ) {
                selectedPreview = nil
            }
        }
    }
}

private func fittedSingleImageSize(for imageSize: CGSize) -> CGSize {
    guard imageSize.width > 0, imageSize.height > 0 else {
        return CGSize(width: 180, height: 140)
    }
    let ratio = imageSize.width / imageSize.height
    let maxW: CGFloat = 236
    let maxH: CGFloat = 250
    let minW: CGFloat = 104
    let minH: CGFloat = 88

    var width: CGFloat
    var height: CGFloat
    if ratio >= 1 {
        width = maxW
        height = width / ratio
        if height > maxH {
            height = maxH
            width = height * ratio
        }
        height = max(minH, height)
    } else {
        height = maxH
        width = height * ratio
        if width > maxW {
            width = maxW
            height = width / ratio
        }
        width = max(minW, width)
    }
    return CGSize(width: round(width), height: round(height))
}

private struct AuthenticatedImageThumbnail: View {
    let path: String
    let store: ApprovalStore
    let fixedTileSize: CGSize?
    let onTap: (UIImage) -> Void

    @State private var uiImage: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let uiImage {
                let targetSize = fixedTileSize ?? fittedSingleImageSize(for: uiImage.size)
                let radius: CGFloat = fixedTileSize == nil ? 14 : 12
                Button {
                    onTap(uiImage)
                } label: {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: targetSize.width, height: targetSize.height)
                        .clipped()
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: fixedTileSize == nil ? 10 : 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(fixedTileSize == nil ? 5 : 4)
                                .background(.black.opacity(0.48), in: Circle())
                                .padding(6)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.08), radius: 4, y: 2)
                }
                .buttonStyle(.plain)
            } else if failed {
                HStack(spacing: 5) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.caption2)
                    Text("无法加载图片：\(URL(fileURLWithPath: path).lastPathComponent)")
                        .font(.caption2)
                        .lineLimit(1)
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            } else {
                let placeholderSize = fixedTileSize ?? CGSize(width: 144, height: 96)
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    if fixedTileSize == nil {
                        Text("加载图片…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: placeholderSize.width, height: placeholderSize.height)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.06), lineWidth: 0.75)
                )
            }
        }
        .task(id: path) {
            if let data = await store.loadMedia(path: path, thumbnail: true), let decoded = UIImage(data: data) {
                uiImage = decoded
            } else {
                failed = true
            }
        }
    }
}

struct LocalFullScreenImageViewer: View {
    let image: UIImage
    var onDelete: (() -> Void)? = nil
    let onDismiss: () -> Void

    @State private var showControls = true
    @State private var isZoomed = false
    @State private var dragOffset: CGSize = .zero
    @State private var showShareSheet = false

    private var dismissProgress: CGFloat {
        min(1, max(0, abs(dragOffset.height) / 260))
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(Double(1.0 - dismissProgress * 0.7))
                .ignoresSafeArea()

            ZoomableImageScrollView(
                image: image,
                isZoomed: $isZoomed,
                onSingleTap: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                }
            )
            .ignoresSafeArea()
            .offset(y: dragOffset.height)
            .scaleEffect(1.0 - dismissProgress * 0.14)
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        guard !isZoomed else { return }
                        if abs(value.translation.height) > abs(value.translation.width) {
                            dragOffset = value.translation
                        }
                    }
                    .onEnded { value in
                        guard !isZoomed else {
                            dragOffset = .zero
                            return
                        }
                        if abs(value.translation.height) > 110 || abs(value.predictedEndTranslation.height) > 280 {
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                dragOffset = .zero
                            }
                        }
                    }
            )

            if showControls {
                VStack {
                    HStack {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.ultraThinMaterial, in: Circle())
                        }

                        Spacer()

                        Text("待发送预览 · \(Int(image.size.width * image.scale)) × \(Int(image.size.height * image.scale))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.ultraThinMaterial, in: Capsule())

                        Spacer()

                        HStack(spacing: 10) {
                            if let onDelete {
                                Button(role: .destructive) {
                                    onDelete()
                                    onDismiss()
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.red)
                                        .frame(width: 36, height: 36)
                                        .background(.ultraThinMaterial, in: Circle())
                                }
                            }
                            Button {
                                showShareSheet = true
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer()

                    Text("双击缩放 · 下滑关闭")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.35), in: Capsule())
                        .padding(.bottom, 16)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showControls)
        .sheet(isPresented: $showShareSheet) {
            ImageShareSheet(items: [image])
                .presentationDetents([.medium, .large])
        }
    }
}

private struct FullScreenImageViewer: View {
    let path: String
    let previewImage: UIImage
    let store: ApprovalStore
    let onDismiss: () -> Void

    @State private var displayImage: UIImage?
    @State private var isLoadingHD = true
    @State private var showControls = true
    @State private var isZoomed = false
    @State private var dragOffset: CGSize = .zero
    @State private var showShareSheet = false

    private var activeImage: UIImage {
        displayImage ?? previewImage
    }

    private var dismissProgress: CGFloat {
        min(1, max(0, abs(dragOffset.height) / 260))
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(Double(1.0 - dismissProgress * 0.7))
                .ignoresSafeArea()

            ZoomableImageScrollView(
                image: activeImage,
                isZoomed: $isZoomed,
                onSingleTap: {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                }
            )
            .ignoresSafeArea()
            .offset(y: dragOffset.height)
            .scaleEffect(1.0 - dismissProgress * 0.14)
            .simultaneousGesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        guard !isZoomed else { return }
                        if abs(value.translation.height) > abs(value.translation.width) {
                            dragOffset = value.translation
                        }
                    }
                    .onEnded { value in
                        guard !isZoomed else {
                            dragOffset = .zero
                            return
                        }
                        if abs(value.translation.height) > 110 || abs(value.predictedEndTranslation.height) > 280 {
                            onDismiss()
                        } else {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                dragOffset = .zero
                            }
                        }
                    }
            )

            if showControls {
                VStack {
                    HStack {
                        Button {
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.ultraThinMaterial, in: Circle())
                        }

                        Spacer()

                        HStack(spacing: 6) {
                            if isLoadingHD {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Text("加载原图…")
                                    .font(.caption2)
                                    .foregroundStyle(.white.opacity(0.9))
                            } else {
                                Text("原图 · \(Int(activeImage.size.width * activeImage.scale)) × \(Int(activeImage.size.height * activeImage.scale))")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())

                        Spacer()

                        Button {
                            showShareSheet = true
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    Spacer()

                    Text("双击缩放 · 下滑关闭")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.65))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.35), in: Capsule())
                        .padding(.bottom, 16)
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(!showControls)
        .task(id: path) {
            isLoadingHD = true
            if let hdData = await store.loadMedia(path: path, thumbnail: false),
               let hdImage = UIImage(data: hdData) {
                displayImage = hdImage
            }
            isLoadingHD = false
        }
        .sheet(isPresented: $showShareSheet) {
            ImageShareSheet(items: [activeImage])
                .presentationDetents([.medium, .large])
        }
    }
}

private final class ZoomableHostingScrollView: UIScrollView {
    let imageView = UIImageView()
    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != .zero else { return }
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            zoomScale = 1.0
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            centerImageView()
        } else if zoomScale <= minimumZoomScale + 0.01 && imageView.frame.size != bounds.size {
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
            centerImageView()
        }
    }

    func centerImageView() {
        let offsetX = max((bounds.width - contentSize.width) * 0.5, 0)
        let offsetY = max((bounds.height - contentSize.height) * 0.5, 0)
        imageView.center = CGPoint(
            x: contentSize.width * 0.5 + offsetX,
            y: contentSize.height * 0.5 + offsetY
        )
    }
}

private struct ZoomableImageScrollView: UIViewRepresentable {
    let image: UIImage
    @Binding var isZoomed: Bool
    let onSingleTap: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isZoomed: $isZoomed, onSingleTap: onSingleTap)
    }

    func makeUIView(context: Context) -> ZoomableHostingScrollView {
        let scrollView = ZoomableHostingScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.imageView.image = image
        context.coordinator.scrollView = scrollView

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        return scrollView
    }

    func updateUIView(_ scrollView: ZoomableHostingScrollView, context: Context) {
        if scrollView.imageView.image !== image {
            scrollView.imageView.image = image
            if scrollView.zoomScale <= 1.01 && scrollView.bounds.size != .zero {
                scrollView.imageView.frame = CGRect(origin: .zero, size: scrollView.bounds.size)
                scrollView.contentSize = scrollView.bounds.size
                scrollView.centerImageView()
            }
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        @Binding var isZoomed: Bool
        let onSingleTap: () -> Void
        weak var scrollView: ZoomableHostingScrollView?

        init(isZoomed: Binding<Bool>, onSingleTap: @escaping () -> Void) {
            self._isZoomed = isZoomed
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? ZoomableHostingScrollView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let zoomed = scrollView.zoomScale > 1.02
            if isZoomed != zoomed {
                DispatchQueue.main.async { self.isZoomed = zoomed }
            }
            (scrollView as? ZoomableHostingScrollView)?.centerImageView()
        }

        @objc func handleSingleTap() {
            onSingleTap()
        }

        @objc func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = recognizer.location(in: scrollView.imageView)
                let targetScale: CGFloat = 2.8
                let w = scrollView.bounds.width / targetScale
                let h = scrollView.bounds.height / targetScale
                let zoomRect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }
    }
}

private struct ImageShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

@MainActor
func stripMarkdownForPreview(_ source: String) -> String {
    MarkdownParseCache.shared.preview(for: source)
}

func cleanMessageForCopy(_ source: String) -> String {
    source
        .replacingOccurrences(
            of: #"\[用户从手机上传了\s*\d+\s*张图片[^\]]*\]"#,
            with: "",
            options: [.regularExpression]
        )
        .replacingOccurrences(
            of: #"!\[[^\]]*\]\((?:file://)?/[^)\s]+\.(?:png|jpe?g|webp|gif|heic)\)"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - Quota Helpers (Strictly Separated AGY vs Codex)

enum QuotaProviderTab: String, CaseIterable, Identifiable {
    case antigravity
    case codex

    var id: String { rawValue }
    var label: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        }
    }
}

struct ActiveModelQuotaAlert: Equatable {
    let poolName: String
    let remainingPercent: Int
    let windowLabel: String
    let resetHint: String?
    var isExhausted: Bool { remainingPercent <= 0 }
}

func formatQuotaResetLocal(_ iso: String?) -> String? {
    guard let iso, !iso.isEmpty else { return nil }
    let parser = ISO8601DateFormatter()
    parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var date = parser.date(from: iso)
    if date == nil {
        parser.formatOptions = [.withInternetDateTime]
        date = parser.date(from: iso)
    }
    guard let date else { return nil }
    let fmt = DateFormatter()
    if Calendar.current.isDateInToday(date) {
        fmt.dateFormat = "HH:mm"
        return "今天 \(fmt.string(from: date))"
    }
    fmt.dateFormat = "MM-dd HH:mm"
    return fmt.string(from: date)
}

private func quotaWindowShortLabel(_ window: String) -> String {
    switch window {
    case "5h": "5h"
    case "weekly": "周"
    default: window
    }
}

private func matchingQuotaGroups(for provider: AgentProvider, modelText: String, usage: QuotaUsage?) -> [QuotaGroup] {
    guard provider != .deepseek && provider != .claude, let groups = usage?.groups, !groups.isEmpty else { return [] }
    let lower = modelText.lowercased()
    if provider == .codex {
        return groups.filter { $0.name.lowercased().contains("codex") }
    }
    let agyGroups = groups.filter { !$0.name.lowercased().contains("codex") }
    if lower.contains("claude") || lower.contains("gpt") {
        return agyGroups.filter {
            let n = $0.name.lowercased()
            return n.contains("claude") || n.contains("gpt")
        }
    }
    if lower.contains("gemini") || lower.contains("orchestrator") || lower == "pro" || lower == "flash" || lower == "flash_lite" {
        return agyGroups.filter { $0.name.lowercased().contains("gemini") }
    }
    // Default (empty) Antigravity model routes to Gemini pool first.
    let gemini = agyGroups.filter { $0.name.lowercased().contains("gemini") }
    return gemini.isEmpty ? agyGroups : gemini
}

func isModelFamilyExhausted(familyName: String, provider: AgentProvider, usage: QuotaUsage?) -> Bool {
    let groups = matchingQuotaGroups(for: provider, modelText: familyName, usage: usage)
    return groups.flatMap(\.buckets).contains { $0.remainingPercent <= 0 }
}

func quotaAlertFor(provider: AgentProvider, selectedModelId: String, usage: QuotaUsage?) -> ActiveModelQuotaAlert? {
    let groups = matchingQuotaGroups(for: provider, modelText: selectedModelId, usage: usage)
    var worst: (groupName: String, bucket: QuotaBucket)?
    for group in groups {
        for bucket in group.buckets where bucket.remainingPercent <= 10 {
            if let current = worst {
                if bucket.remainingPercent < current.bucket.remainingPercent {
                    worst = (group.name, bucket)
                }
            } else {
                worst = (group.name, bucket)
            }
        }
    }
    guard let worst else { return nil }
    let shortPool: String
    let lower = worst.groupName.lowercased()
    if lower.contains("codex") {
        shortPool = "Codex"
    } else if lower.contains("claude") || lower.contains("gpt") {
        shortPool = "Claude / GPT"
    } else if lower.contains("gemini") {
        shortPool = "Gemini"
    } else {
        shortPool = worst.groupName
    }
    return ActiveModelQuotaAlert(
        poolName: shortPool,
        remainingPercent: worst.bucket.remainingPercent,
        windowLabel: quotaWindowShortLabel(worst.bucket.window),
        resetHint: formatQuotaResetLocal(worst.bucket.resetTime)
    )
}

// MARK: - Compact Quota Bar (Strictly Separated AGY vs Codex)

struct CompactQuotaBar: View {
    let usage: QuotaUsage?
    let isLoading: Bool
    var providerFilter: String = "all"
    let onTap: (QuotaProviderTab) -> Void

    private var agyGroups: [QuotaGroup] {
        (usage?.groups ?? []).filter { !$0.name.lowercased().contains("codex") }
    }

    private var geminiBuckets: (fiveH: QuotaBucket?, weekly: QuotaBucket?) {
        guard let group = agyGroups.first(where: { $0.name.lowercased().contains("gemini") }) else {
            return (nil, nil)
        }
        return (
            group.buckets.first(where: { $0.window == "5h" }),
            group.buckets.first(where: { $0.window == "weekly" })
        )
    }

    private var claudeAlertBucket: QuotaBucket? {
        guard let group = agyGroups.first(where: {
            let n = $0.name.lowercased()
            return n.contains("claude") || n.contains("gpt")
        }) else { return nil }
        return group.buckets.filter { $0.remainingPercent <= 20 }.min { $0.remainingPercent < $1.remainingPercent }
    }

    private var codexBuckets: [QuotaBucket] {
        guard let group = (usage?.groups ?? []).first(where: { $0.name.lowercased().contains("codex") }) else {
            return []
        }
        return group.buckets
    }

    private var hasAgyLow: Bool {
        agyGroups.flatMap(\.buckets).contains { $0.remainingPercent < 20 }
    }

    private var hasCodexLow: Bool {
        codexBuckets.contains { $0.remainingPercent < 20 }
    }

    var body: some View {
        if providerFilter != "deepseek" && providerFilter != "claude" {
            VStack(spacing: 0) {
                if providerFilter != "codex" {
                    agyRow
                }
                if providerFilter == "all" {
                    Divider()
                        .padding(.leading, 32)
                }
                if providerFilter != "antigravity" {
                    codexRow
                }
            }
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(
                        (providerFilter == "codex" ? hasCodexLow : (providerFilter == "antigravity" ? hasAgyLow : (hasAgyLow || hasCodexLow)))
                            ? Color.orange.opacity(0.35)
                            : Color.primary.opacity(0.06),
                        lineWidth: 0.75
                    )
            )
        }
    }

    private var agyRow: some View {
        Button {
            onTap(.antigravity)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: hasAgyLow ? "exclamationmark.triangle.fill" : "sparkles")
                    .font(.caption.bold())
                    .foregroundStyle(hasAgyLow ? .orange : .indigo)
                    .frame(width: 14)

                Text("AGY")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                if isLoading && usage == nil {
                    ProgressView().controlSize(.mini)
                    Text("同步中…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if geminiBuckets.fiveH == nil && geminiBuckets.weekly == nil && claudeAlertBucket == nil {
                    Text(usage?.error != nil ? "暂不可用" : "点击查看")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 4) {
                        if let fiveH = geminiBuckets.fiveH {
                            quotaChip(label: "5h", percent: fiveH.remainingPercent)
                        }
                        if let weekly = geminiBuckets.weekly {
                            quotaChip(label: "周", percent: weekly.remainingPercent)
                        }
                        if let claudeLow = claudeAlertBucket {
                            quotaChip(label: "Claude", percent: claudeLow.remainingPercent)
                        }
                    }
                }

                Spacer(minLength: 2)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var codexRow: some View {
        Button {
            onTap(.codex)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: hasCodexLow ? "exclamationmark.triangle.fill" : "terminal.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(hasCodexLow ? .orange : .mint)
                    .frame(width: 14)

                Text("Codex")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)

                if isLoading && usage == nil {
                    ProgressView().controlSize(.mini)
                    Text("同步中…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if codexBuckets.isEmpty {
                    Text("暂无数据")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 4) {
                        ForEach(codexBuckets.prefix(2)) { bucket in
                            quotaChip(label: quotaWindowShortLabel(bucket.window), percent: bucket.remainingPercent)
                        }
                    }
                }

                Spacer(minLength: 2)

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func quotaChip(label: String, percent: Int) -> some View {
        let tint: Color = percent <= 0 ? .red : (percent >= 50 ? .green : (percent >= 20 ? .orange : .red))
        return HStack(spacing: 3) {
            Text(label)
                .foregroundStyle(percent <= 0 ? Color.red : Color.secondary)
            Text(percent <= 0 ? "已用完" : "\(percent)%")
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(tint.opacity(0.12), in: Capsule())
    }
}

// MARK: - Inline In-Chat Quota Panel

struct InChatQuotaPanel: View {
    let provider: AgentProvider
    let usage: QuotaUsage?
    let isLoading: Bool
    let onRefresh: () -> Void
    let onOpenDetail: () -> Void
    let onClose: () -> Void

    private var accentColor: Color {
        provider == .codex ? .mint : .indigo
    }

    private var filteredGroups: [QuotaGroup] {
        (usage?.groups ?? []).filter { group in
            let isCodex = group.name.lowercased().contains("codex")
            return provider == .codex ? isCodex : !isCodex
        }
    }

    private func shortGroupTitle(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("codex") { return "Codex Pro" }
        if lower.contains("claude") || lower.contains("gpt") { return "Claude / GPT" }
        if lower.contains("gemini") { return "Gemini" }
        return name
    }

    private func percentTint(_ percent: Int) -> Color {
        if percent <= 0 { return .red }
        if percent >= 50 { return .green }
        if percent >= 20 { return .orange }
        return .red
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: provider == .codex ? "terminal.fill" : "sparkles")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(accentColor)
                Text(provider == .codex ? "Codex 剩余额度" : "Antigravity 剩余额度")
                    .font(.caption.bold())
                    .foregroundStyle(.primary)

                Spacer()

                Button(action: onRefresh) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isLoading)

                Button("详情", action: onOpenDetail)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .buttonStyle(.plain)

                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }

            if filteredGroups.isEmpty {
                HStack(spacing: 6) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(isLoading ? "正在从 Mac 获取最新额度…" : (usage?.error ?? "暂无当前引擎额度数据"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(filteredGroups) { group in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(shortGroupTitle(group.name))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                ForEach(group.buckets.prefix(2)) { bucket in
                                    let tint = percentTint(bucket.remainingPercent)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 4) {
                                            Text(quotaWindowShortLabel(bucket.window))
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(.secondary)
                                            Spacer(minLength: 2)
                                            Text(bucket.remainingPercent <= 0 ? "已用完" : "\(bucket.remainingPercent)%")
                                                .font(.system(size: 11, weight: .bold).monospacedDigit())
                                                .foregroundStyle(tint)
                                        }

                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(Color.primary.opacity(0.08))
                                                Capsule()
                                                    .fill(tint.gradient)
                                                    .frame(
                                                        width: bucket.remainingPercent <= 0
                                                            ? 0
                                                            : max(4, geo.size.width * CGFloat(min(100, bucket.remainingPercent)) / 100.0)
                                                    )
                                            }
                                        }
                                        .frame(height: 4.5)

                                        if let reset = formatQuotaResetLocal(bucket.resetTime) {
                                            Text("刷新 \(reset)")
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(bucket.remainingPercent <= 0 ? Color.red : Color.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(accentColor.opacity(0.22), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.06), radius: 5, y: 2)
    }
}

// MARK: - Quota Banner & Detail Sheet

struct QuotaBannerCard: View {
    let usage: QuotaUsage?
    let isLoading: Bool
    let onTap: () -> Void
    let onRefresh: () -> Void

    private var summaryBuckets: [(label: String, bucket: QuotaBucket)] {
        guard let groups = usage?.groups else { return [] }
        var out: [(String, QuotaBucket)] = []
        for group in groups {
            let short = group.name.lowercased().contains("gemini") ? "Gemini" : "Claude/GPT"
            if let fiveH = group.buckets.first(where: { $0.window == "5h" }) {
                out.append(("\(short) 5h", fiveH))
            }
            if let weekly = group.buckets.first(where: { $0.window == "weekly" }) {
                out.append(("\(short) 周", weekly))
            }
        }
        return out
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.67percent")
                        .font(.caption.bold())
                        .foregroundStyle(.indigo)
                    Text("Antigravity 剩余额度")
                        .font(.caption.bold())
                        .foregroundStyle(.primary)
                    Spacer()
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Button(action: onRefresh) {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption2.bold())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.tertiary)
                }

                if summaryBuckets.isEmpty {
                    HStack {
                        Text(isLoading ? "正在获取最新额度…" : (usage?.error ?? "点击查看账号额度"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 8) {
                        ForEach(summaryBuckets, id: \.bucket.id) { entry in
                            QuotaMiniMeter(label: entry.label, percent: entry.bucket.remainingPercent)
                        }
                    }
                }
            }
            .padding(12)
            .background(
                LinearGradient(
                    colors: [Color.indigo.opacity(0.09), Color.blue.opacity(0.05)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 14)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(Color.indigo.opacity(0.18), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct QuotaMiniMeter: View {
    let label: String
    let percent: Int

    private var tint: Color {
        if percent >= 50 { return .green }
        if percent >= 20 { return .orange }
        return .red
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("\(percent)%")
                    .font(.caption2.bold().monospacedDigit())
                    .foregroundStyle(tint)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: max(4, geo.size.width * CGFloat(max(0, min(100, percent))) / 100.0))
                }
            }
            .frame(height: 5)
        }
    }
}

struct QuotaDetailSheet: View {
    let usage: QuotaUsage?
    let isLoading: Bool
    var initialTab: QuotaProviderTab = .antigravity
    let onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: QuotaProviderTab = .antigravity

    private var visibleGroups: [QuotaGroup] {
        (usage?.groups ?? []).filter { group in
            let isCodex = group.name.lowercased().contains("codex")
            return selectedTab == .codex ? isCodex : !isCodex
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("额度来源", selection: $selectedTab) {
                        ForEach(QuotaProviderTab.allCases) { tab in
                            Text(tab.label).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                if !visibleGroups.isEmpty {
                    ForEach(visibleGroups) { group in
                        Section {
                            ForEach(group.buckets) { bucket in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text(bucketTitle(bucket))
                                            .font(.subheadline.weight(.semibold))
                                        if bucket.remainingPercent <= 0 {
                                            Text("额度已用完")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.red.opacity(0.16), in: Capsule())
                                                .foregroundStyle(.red)
                                        }
                                        Spacer()
                                        Text("\(bucket.remainingPercent)%")
                                            .font(.headline.bold().monospacedDigit())
                                            .foregroundStyle(tint(bucket.remainingPercent))
                                    }
                                    ProgressView(value: bucket.remainingFraction)
                                        .tint(tint(bucket.remainingPercent))
                                    if let reset = formatQuotaResetLocal(bucket.resetTime) {
                                        Text("刷新时间：\(reset)")
                                            .font(.caption)
                                            .foregroundStyle(bucket.remainingPercent <= 0 ? Color.red : Color.secondary)
                                    }
                                    if let desc = bucket.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        } header: {
                            Text(group.name)
                        } footer: {
                            if let desc = group.description, !desc.isEmpty {
                                Text(desc)
                            }
                        }
                    }
                } else {
                    ContentUnavailableView(
                        isLoading ? "正在刷新额度…" : "暂无 \(selectedTab.label) 额度数据",
                        systemImage: "gauge.with.dots.needle.33percent",
                        description: Text(usage?.error ?? "点击右上角刷新按钮从 Mac 获取最新额度。")
                    )
                }
            }
            .navigationTitle("模型剩余额度")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                selectedTab = initialTab
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        onRefresh()
                    } label: {
                        if isLoading {
                            ProgressView()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func bucketTitle(_ bucket: QuotaBucket) -> String {
        switch bucket.window {
        case "5h": "5 小时滚动额度"
        case "weekly": "每周总额度"
        default: bucket.name
        }
    }

    private func tint(_ percent: Int) -> Color {
        if percent <= 0 { return .red }
        if percent >= 50 { return .green }
        if percent >= 20 { return .orange }
        return .red
    }
}
