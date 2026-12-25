import Foundation

/// Split the full message before rasterizing so the size of each bitmap stays manageable.
public struct MessageImagePage: Sendable {
    public private(set) var images: [Int] = []
    public private(set) var blocks: [MarkdownBlock] = []

    public static func pages(text: String, imageCount: Int) -> [Self] {
        var result = [Self()]
        var used = 0
        func reserve(_ lines: Int) {
            if used > 0 && used + lines > 105 {
                result.append(Self())
                used = 0
            }
            used += lines
        }
        for i in 0..<imageCount {
            reserve(28)
            result[result.count - 1].images.append(i)
        }
        func append(_ block: MarkdownBlock, lines: Int) {
            reserve(lines + 1)
            result[result.count - 1].blocks.append(block)
        }
        func split(_ value: String, make: (String) -> MarkdownBlock) {
            var section = ""
            var lines = 1
            var column = 0
            for ch in value {
                if ch.isNewline || column == 22 {
                    lines += 1
                    column = 0
                }
                if lines > 96 {
                    append(make(section), lines: 96)
                    section = ""
                    lines = 1
                }
                section.append(ch)
                if !ch.isNewline { column += 1 }
            }
            if !section.isEmpty { append(make(section), lines: lines) }
        }
        let source = imageCount > 0 && text == "[图片]" ? "" : text
        for block in MarkdownBlock.parse(source) {
            switch block {
            case let .paragraph(id, value): split(value) { .paragraph(id: id, text: $0) }
            case let .heading(id, level, value): split(value) { .heading(id: id, level: level, text: $0) }
            case let .quote(id, value): split(value) { .quote(id: id, text: $0) }
            case let .code(id, language, value): split(value) { .code(id: id, language: language, content: $0) }
            case let .listItem(id, marker, value):
                var first = true
                split(value) { part in
                    defer { first = false }
                    return .listItem(id: id, marker: first ? marker : "", text: part)
                }
            case let .table(id, table):
                let columns = table.header.count
                if columns > 5 || (table.rows + [table.header]).contains(where: { $0.contains { $0.count > 200 || $0.contains("\n") } }) {
                    for row in table.rows.isEmpty ? [table.header] : table.rows {
                        for (col, cell) in row.enumerated() {
                            let value = table.rows.isEmpty ? cell : "**" + table.header[col] + "**  " + cell
                            split(value) { .paragraph(id: id, text: $0) }
                        }
                        append(.divider(id: id), lines: 1)
                    }
                } else {
                    let width = max(1, 22 / max(columns, 1))
                    func height(_ row: [String]) -> Int { 2 + (row.map(\.count).max() ?? 0) / width }
                    var rows: [[String]] = []
                    var lines = height(table.header)
                    func emit() {
                        append(.table(id: id, table: MarkdownTable(header: table.header, alignments: table.alignments, rows: rows)), lines: lines)
                    }
                    for row in table.rows {
                        if !rows.isEmpty && lines + height(row) > 96 {
                            emit()
                            rows = []
                            lines = height(table.header)
                        }
                        rows.append(row)
                        lines += height(row)
                    }
                    emit()
                }
            case .divider: append(block, lines: 1)
            }
        }
        if used == 0 && !text.isEmpty { split(text) { .paragraph(id: 0, text: $0) } }
        return result
    }
}
