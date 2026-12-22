import Testing
import AntigravityRemoteShared

@Test func previewBounds() {
    #expect(messagePreview("").isEmpty)
    #expect(messagePreview("普通消息") == "普通消息")
    let long = String(repeating: "👩‍💻", count: 2200)
    #expect(messagePreview(long + "末") == long)
    let rows = Array(repeating: "- 项", count: 100).joined(separator: "\r\n")
    #expect(messagePreview(rows + "\r\n- 末") == rows)
    #expect(messagePreview(String(repeating: "- 项\n", count: 50000)).count == 399)
}
