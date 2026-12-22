import Foundation

public enum MarkdownBlock: Equatable, Identifiable, Sendable {
    case heading(id: Int, level: Int, text: String)
    case paragraph(id: Int, text: String)
    case code(id: Int, language: String?, content: String)
    case listItem(id: Int, marker: String, text: String)
    case quote(id: Int, text: String)
    case table(id: Int, table: MarkdownTable)
    case divider(id: Int)

    public var id: Int {
        switch self {
        case let .heading(id, _, _),
             let .paragraph(id, _),
             let .code(id, _, _),
             let .listItem(id, _, _),
             let .quote(id, _),
             let .table(id, _),
             let .divider(id):
            return id
        }
    }

    public static func parse(_ source: String) -> [MarkdownBlock] {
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
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let fence = trimmed.prefix { $0 == trimmed.first }
                flushParagraph()
                let lang = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < lines.count {
                    if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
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

            if let table = MarkdownTable.parse(lines, at: i) {
                flushParagraph()
                result.append(.table(id: nextId, table: table))
                nextId += 1
                i += 2 + table.rows.count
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
