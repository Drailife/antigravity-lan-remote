import Foundation

/// 聊天消息中的管道表格。单元格保留行内 Markdown，交给现有富文本渲染器。
public struct MarkdownTable: Equatable, Sendable {
    public enum Alignment: Sendable {
        case leading, center, trailing
    }

    public let header: [String]
    public let alignments: [Alignment]
    public let rows: [[String]]

    static func parse(_ lines: [String], at index: Int) -> Self? {
        guard index + 1 < lines.count, lines[index].contains("|"),
              lines[index + 1].contains("-"),
              let separators = splitRow(lines[index + 1]),
              let header = splitRow(lines[index]), header.count == separators.count,
              !header.isEmpty else { return nil }

        var alignments: [Alignment] = []
        for separator in separators {
            var rule = separator[...]
            let left = rule.first == ":"
            if left { rule.removeFirst() }
            let right = rule.last == ":"
            if right { rule.removeLast() }
            guard !rule.isEmpty && rule.allSatisfy({ $0 == "-" }) else { return nil }
            alignments.append(right ? (left ? .center : .trailing) : .leading)
        }

        var rows: [[String]] = []
        for line in lines.dropFirst(index + 2) {
            guard let row = splitRow(line) else { break }
            // 多余的分隔符可能属于最后一格的正文，避免截掉内容。
            if row.count > header.count {
                let last = header.count - 1
                rows.append(Array(row.prefix(last)) + [row[last...].joined(separator: " | ")])
            } else {
                rows.append(row)
            }
        }
        return Self(header: header, alignments: alignments, rows: rows)
    }

    private static func splitRow(_ line: String) -> [String]? {
        guard line.contains("|") else { return nil }
        let text = line.trimmingCharacters(in: .whitespaces)
        guard !text.hasPrefix("```"), !text.hasPrefix("~~~") else { return nil }
        var cells: [String] = []
        var cell = ""
        var codeTicks = 0
        var rest = text[...]
        var hasSeparator = false
        while let character = rest.popFirst() {
            if character == "\\", let next = rest.first, next == "|" || next == "\\" || next == "`" {
                if next != "|" { cell.append(character) }
                cell.append(rest.removeFirst())
            } else if character == "`" {
                let extra = rest.prefix { $0 == "`" }
                let count = extra.count + 1
                if codeTicks == 0 { codeTicks = count }
                else if count == codeTicks { codeTicks = 0 }
                cell.append(character)
                cell.append(contentsOf: extra)
                rest = rest.dropFirst(extra.count)
            } else if character == "<", codeTicks == 0,
                      let tag = rest.prefix(5).firstIndex(of: ">"),
                      ["br", "br/", "br /"].contains(rest[..<tag].lowercased()) {
                cell.append("\n")
                rest = rest[rest.index(after: tag)...]
            } else if character == "|" && codeTicks == 0 {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
                hasSeparator = true
            } else {
                cell.append(character)
            }
        }
        guard hasSeparator else { return nil }
        if !cell.isEmpty { cells.append(cell.trimmingCharacters(in: .whitespaces)) }
        if text.hasPrefix("|") { cells.removeFirst() }
        return cells.isEmpty ? nil : cells
    }
}
