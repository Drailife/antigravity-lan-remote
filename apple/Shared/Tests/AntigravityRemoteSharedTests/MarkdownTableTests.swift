import Testing
import AntigravityRemoteShared

@Test func markdownMixedTableBlocks() {
    let blocks = MarkdownBlock.parse("摘要\r\n| 引擎 | 状态 | 数量 |\r\n| :--- | :---: | ---: |\r\n| **Codex** | ✅ | 12 |\r\n说明\n\n---")
    #expect(blocks.map(\.id) == [0, 1, 2, 3])
    #expect(blocks.first == .paragraph(id: 0, text: "摘要"))
    guard case let .table(_, table) = blocks.dropFirst().first else {
        Issue.record("期望包含表格"); return
    }
    #expect(table.header == ["引擎","状态","数量"])
    #expect(table.alignments == [.leading,.center,.trailing])
    #expect(table.rows == [["**Codex**", "✅", "12"]])
    #expect(blocks.dropFirst(2).first == .paragraph(id: 2, text: "说明"))
    #expect(blocks.last == .divider(id: 3))
}

@Test func markdownEscapedTableCells() {
    let blocks = MarkdownBlock.parse(#"""
    路径 | 表达式 | 备注
    --- | :--: | --:
    a\|b | `a | b` |
    | | ``x`|y`` | ✅ |
    | 只有一格 |
    x | y | z | 仍保留
    """#)
    guard case let .table(_, table) = blocks.first else {
        Issue.record("无外框表格解析失败"); return
    }
    #expect(table.rows == [["a|b", "`a | b`"], ["", "``x`|y``", "✅"], ["只有一格"], ["x","y","z | 仍保留"]])
}

@Test func markdownCodeAndPartialTables() {
    let text = "| A | B |\n| --- | --- |\n| a | b |"
    for fence in ["```", "~~~"] {
        let blocks = MarkdownBlock.parse(fence + "md\n" + text + "\n" + fence)
        #expect(blocks == [.code(id: 0, language: "md", content: text)])
    }
    for input in ["a | b", "a | b\n---", "a | b\n--- | words", "a | b\n--- | --- | ---", "a | b\n|:|:|"] {
        #expect(!MarkdownBlock.parse(input).contains { if case .table = $0 { true } else { false } })
    }
    guard case let .table(_, partial) = MarkdownBlock.parse("| A | B |\n| - | - |").first else {
        Issue.record("流式消息的表头应可独立显示"); return
    }
    #expect(partial.rows.isEmpty)
    #expect(MarkdownBlock.parse(text + "\n\n" + text).count == 2)
}

@Test func tableLineBreaksAndLargeInput() {
    let source = "名称 | 说明\n---|---\n" + String(repeating: "甲<br>乙<BR />丙 | `<br>`\n", count: 500)
    guard case let .table(_, table) = MarkdownBlock.parse(source).first else {
        Issue.record("长表格未解析"); return
    }
    #expect(table.rows.count == 500)
    #expect(table.rows.last == ["甲\n乙\n丙", "`<br>`"])
}
