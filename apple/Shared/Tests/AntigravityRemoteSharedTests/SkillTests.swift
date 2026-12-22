import Foundation
import Testing
import AntigravityRemoteShared

@Test func pickerScopesRequestAndRejectsForeignOrUntaggedSkills() async throws {
    let mock = MockHTTP { request in
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == [.init(name: "provider", value: "codex"), .init(name: "refresh", value: "1")])
        return (200, #"""
        {"skills":[{"name":"a","description":"","provider":"antigravity"},
                   {"name":"a","description":"","provider":"codex"},
                   {"name":"a","description":"","provider":"codex"},
                   {"name":"other","description":"","provider":"deepseek"},
                   {"name":"old","description":""}]}
        """#)
    }
    let client = LanBridgeClient(profile: testProfile, platform: "ios", httpTransport: mock)
    let options = try await client.fetchSkills(provider: .codex, refresh: true)
    #expect(options.map(\.invocation) == ["$a"])
}

@Test func skillPrefixPreservesDraftAndPaths() {
    let a = SkillOption(name: "grill-me", provider: .codex)
    let b = SkillOption(name: "codex-swarm", provider: .antigravity)
    let text = "/Users/test/code\n下一行"
    let draft = b.inserting(into: text, replacing: nil)
    #expect(draft == "/codex-swarm " + text)
    #expect(b.removingPrefix(from: draft) == text)
    #expect(b.removingPrefix(from: "/codex-swarm-extra foo") == "/codex-swarm-extra foo")
    #expect(a.inserting(into: draft, replacing: b) == "$grill-me " + text)
    #expect(a.inserting(into: "$grill-me 已有内容", replacing: nil) == "$grill-me 已有内容")
}
