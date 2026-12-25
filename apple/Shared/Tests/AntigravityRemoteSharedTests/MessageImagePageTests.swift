import Testing
@testable import AntigravityRemoteShared

@Test func imageExportIncludesFullTextAndAttachments() {
    let source = String(repeating: "中文测试🙂abc", count: 700) + "最后一行"
    let pages = MessageImagePage.pages(text: source, imageCount: 5)
    #expect(pages.count > 1)
    #expect(pages.flatMap(\.images) == [0,1,2,3,4])
    let body = pages.flatMap(\.blocks).compactMap { block -> String? in
        if case let .paragraph(_, value) = block { return value }
        return nil
    }.joined()
    #expect(body == source)
    let photo = MessageImagePage.pages(text: "[图片]", imageCount: 1)
    #expect(photo.first?.blocks.isEmpty == true)
}

@Test func exportKeepsEveryTableRowAndCodeLine() {
    let rows = (1...130).map { "| 行\($0) | 测试 |" }.joined(separator: "\n")
    let code = (1...230).map { "print(\($0))" }.joined(separator: "\n")
    let source = "| 列一 | 列二 |\n| --- | --- |\n" + rows + "\n\n```swift\n" + code + "\n```"
    let pages = MessageImagePage.pages(text: source, imageCount: 0)
    var cells: [String] = []
    var snippets: [String] = []
    for block in pages.flatMap(\.blocks) {
        if case let .table(_, table) = block {
            #expect(table.header == ["列一","列二"])
            cells += table.rows.map { $0[0] }
        }
        if case let .code(_, _, snippet) = block { snippets.append(snippet) }
    }
    #expect(cells == (1...130).map { "行\($0)" })
    #expect(snippets.joined() == code)
}
