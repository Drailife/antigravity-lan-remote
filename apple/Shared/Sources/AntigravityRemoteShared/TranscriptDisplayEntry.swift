public enum TranscriptDisplayEntry: Identifiable, Equatable, Sendable {
    case answer(final: TranscriptItem, process: [TranscriptItem])
    case single(TranscriptItem)
    case toolGroup(id: String, items: [TranscriptItem])

    public var id: String {
        switch self {
        case let .single(item), let .answer(item, _): item.id
        case let .toolGroup(id, _): id
        }
    }
}

public func groupTranscriptItems(_ items: ArraySlice<TranscriptItem>, desktop: Bool = true) -> [TranscriptDisplayEntry] {
    var result: [TranscriptDisplayEntry] = []
    var toolBuffer: [TranscriptItem] = []

    func flushTools() {
        guard !toolBuffer.isEmpty else { return }
        if toolBuffer.count == 1, let only = toolBuffer.first {
            result.append(.single(only))
        } else if let first = toolBuffer.first {
            result.append(.toolGroup(id: "tg_\(first.id)_\(toolBuffer.count)", items: toolBuffer))
        }
        toolBuffer.removeAll(keepingCapacity: true)
    }

    // Only a confirmed final answer can close a group. Never infer turns from proximity.
    var pending: [TranscriptItem] = []
    func flushPending() {
        for item in pending {
            if item.role == .tool { toolBuffer.append(item) }
            else { flushTools(); result.append(.single(item)) }
        }
        pending.removeAll(keepingCapacity: true)
    }

    for item in items {
        if desktop, let turn = item.codexTurnId, !turn.isEmpty,
           item.role == .assistant || item.role == .tool {
            if let last = pending.last, last.codexTurnId != turn || last.conversationId != item.conversationId {
                flushPending()
            }
            if item.role == .assistant && item.forkTurnId == turn {
                flushTools()
                result.append(.answer(final: item, process: pending))
                pending = []
            } else {
                pending.append(item)
            }
            continue
        }
        flushPending()
        if desktop && item.role == .assistant && item.forkTurnId != nil && item.codexTurnId == nil {
            flushTools()
            result.append(.answer(final: item, process: []))
            continue
        }
        let isInlineNotice = item.role == .system && item.toolName == "model_switch"
        if !isInlineNotice && (item.kind == .toolCall || item.kind == .toolResult || item.kind == .status) {
            toolBuffer.append(item)
        } else {
            flushTools()
            result.append(.single(item))
        }
    }
    flushPending()
    flushTools()
    return result
}
