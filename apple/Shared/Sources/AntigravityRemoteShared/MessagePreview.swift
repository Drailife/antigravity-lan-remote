// 限制首次排版的字符数和行数，避免大量列表项同时创建视图。
public func messagePreview(_ text: String) -> Substring {
    var end = text.startIndex
    var lines = 1
    for _ in 0..<2200 {
        guard end < text.endIndex else { break }
        if text[end].isNewline {
            if lines == 100 { break }
            lines += 1
        }
        text.formIndex(after: &end)
    }
    return text[..<end]
}
