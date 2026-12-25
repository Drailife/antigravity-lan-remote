import Foundation
import Observation
import UIKit

struct PendingDraftImage: Identifiable {
    let id: UUID
    let thumbnail: UIImage
    let jpegData: Data

    init(id: UUID = UUID(), thumbnail: UIImage, jpegData: Data) {
        self.id = id
        self.thumbnail = thumbnail
        self.jpegData = jpegData
    }

    func fullImage() -> UIImage? {
        UIImage(data: jpegData)
    }

    static func compress(_ rawData: Data, maxDimension: CGFloat = 1800) -> PendingDraftImage? {
        guard let image = UIImage(data: rawData) else { return nil }
        return compress(image, maxDimension: maxDimension)
    }

    @MainActor
    static func captureAppWindow() -> PendingDraftImage? {
        guard let window = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow,
              !window.bounds.isEmpty else { return nil }
        let bounds = window.bounds
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = true
        format.scale = min(window.traitCollection.displayScale, 1800 / max(bounds.width, bounds.height))
        var captured = false
        let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            captured = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        return captured ? compress(image, maxDimension: 1800) : nil
    }

    private static func compress(_ image: UIImage, maxDimension: CGFloat) -> PendingDraftImage? {
        let size = image.size
        let longest = max(size.width, size.height)
        let finalImage: UIImage
        if longest > maxDimension, longest > 0 {
            let scale = maxDimension / longest
            let targetSize = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1.0
            finalImage = UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }
        } else {
            finalImage = image
        }
        guard let jpeg = finalImage.jpegData(compressionQuality: 0.82) else { return nil }

        // Keep only a small memory-friendly thumbnail; decode full JPEG on demand for preview.
        let thumbSide: CGFloat = 160
        let thumbScale = min(thumbSide / max(size.width, 1), thumbSide / max(size.height, 1), 1.0)
        let thumbSize = CGSize(width: max(1, floor(size.width * thumbScale)), height: max(1, floor(size.height * thumbScale)))
        let thumbFormat = UIGraphicsImageRendererFormat.default()
        thumbFormat.scale = 1.0
        let thumb = UIGraphicsImageRenderer(size: thumbSize, format: thumbFormat).image { _ in
            finalImage.draw(in: CGRect(origin: .zero, size: thumbSize))
        }
        return PendingDraftImage(thumbnail: thumb, jpegData: jpeg)
    }
}

struct ConversationDraft {
    var text: String = ""
    var images: [PendingDraftImage] = []
    var isSending: Bool = false
    var revision: Int = 0

    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty
    }

    var previewLabel: String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !images.isEmpty {
            return "[图片×\(images.count)] \(trimmed)"
        }
        if !trimmed.isEmpty { return trimmed }
        if !images.isEmpty { return "[图片×\(images.count)]" }
        return nil
    }
}

@Observable @MainActor final class ChatDraftStore {
    private var drafts: [String: ConversationDraft] = [:]
    @ObservationIgnored private var persistTasks: [String: Task<Void, Never>] = [:]
    private let textStoragePrefix = "agy.chatDraft.text."

    func key(hostId: String?, conversationId: String) -> String {
        "\(hostId ?? "local")|\(conversationId)"
    }

    func draft(hostId: String?, conversationId: String) -> ConversationDraft {
        let k = key(hostId: hostId, conversationId: conversationId)
        if let existing = drafts[k] { return existing }
        if let persisted = UserDefaults.standard.string(forKey: textStoragePrefix + k), !persisted.isEmpty {
            let restored = ConversationDraft(text: persisted)
            drafts[k] = restored
            return restored
        }
        return ConversationDraft()
    }

    func draftPreview(hostId: String?, conversationId: String) -> String? {
        let d = draft(hostId: hostId, conversationId: conversationId)
        return d.previewLabel
    }

    func setText(_ text: String, hostId: String?, conversationId: String) {
        let k = key(hostId: hostId, conversationId: conversationId)
        var d = drafts[k] ?? ConversationDraft()
        guard d.text != text else { return }
        d.text = text
        d.revision += 1
        save(d, forKey: k)
    }

    func appendImages(_ newImages: [PendingDraftImage], hostId: String?, conversationId: String, maxCount: Int = 4) {
        guard !newImages.isEmpty else { return }
        let k = key(hostId: hostId, conversationId: conversationId)
        var d = drafts[k] ?? ConversationDraft()
        for img in newImages {
            if d.images.count >= maxCount { break }
            d.images.append(img)
        }
        d.revision += 1
        save(d, forKey: k)
    }

    func removeImage(id: UUID, hostId: String?, conversationId: String) {
        let k = key(hostId: hostId, conversationId: conversationId)
        guard var d = drafts[k] else { return }
        d.images.removeAll { $0.id == id }
        d.revision += 1
        save(d, forKey: k)
    }

    func setSending(_ sending: Bool, hostId: String?, conversationId: String) {
        let k = key(hostId: hostId, conversationId: conversationId)
        var d = drafts[k] ?? ConversationDraft()
        d.isSending = sending
        save(d, forKey: k)
    }

    func clearSentSnapshot(sentText: String, sentImageIds: Set<UUID>, hostId: String?, conversationId: String) {
        let k = key(hostId: hostId, conversationId: conversationId)
        guard var d = drafts[k] else { return }
        // Preserve any new text typed while the previous send was in flight.
        if d.text.trimmingCharacters(in: .whitespacesAndNewlines) == sentText {
            d.text = ""
        }
        d.images.removeAll { sentImageIds.contains($0.id) }
        d.isSending = false
        d.revision += 1
        save(d, forKey: k, immediate: true)
    }

    func flushPendingWrites() {
        for (key, task) in persistTasks {
            task.cancel()
            UserDefaults.standard.set(drafts[key]?.text, forKey: textStoragePrefix + key)
        }
        persistTasks.removeAll()
    }

    private func save(_ draft: ConversationDraft, forKey k: String, immediate: Bool = false) {
        if !draft.hasContent && !draft.isSending {
            persistTasks[k]?.cancel()
            persistTasks[k] = nil
            drafts.removeValue(forKey: k)
            UserDefaults.standard.removeObject(forKey: textStoragePrefix + k)
            return
        }
        drafts[k] = draft
        let trimmed = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let storageKey = textStoragePrefix + k
        persistTasks[k]?.cancel()
        if immediate || trimmed.isEmpty {
            persistTasks[k] = nil
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: storageKey)
            } else {
                UserDefaults.standard.set(draft.text, forKey: storageKey)
            }
            return
        }
        let textToSave = draft.text
        persistTasks[k] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            UserDefaults.standard.set(textToSave, forKey: storageKey)
            self.persistTasks[k] = nil
        }
    }
}
