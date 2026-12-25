import Foundation
import Testing
@testable import AntigravityRemoteShared

private func row(_ id: String, _ time: TimeInterval, provider: AgentProvider = .antigravity,
                 project: String? = nil, name: String? = nil, path: String? = nil) -> ConversationSummary {
    var item = ConversationSummary(id: id, title: id, projectPath: path, runState: .idle,
                                   pendingApprovalCount: 0, updatedAt: Date(timeIntervalSince1970: time),
                                   provider: provider)
    item.desktopProjectId = project
    item.desktopProjectName = name
    return item
}

@Test func fixedGroupsBeforeActiveProjects() {
    let recent = row("a", 1, project: "", path: "/auto/wei")
    let other = row("b", 3)
    let cli = row("cli", 2, provider: .codex, project: "", path: "/new-chat")
    let first = row("d", 4, project: "p", name: "项目甲")
    var second = row("e", 5, project: "q", name: "项目乙")
    let groups = ConversationGroup.grouped([second, first, other, recent, cli])
    #expect(groups.map(\.name) == ["最近", "其他会话", "项目乙", "项目甲"])
    #expect(groups.first?.conversations.map(\.id) == ["cli", "a"])
    second.updatedAt = .distantPast
    #expect(ConversationGroup.grouped([first, second, other, recent]).map(\.name) == ["最近", "其他会话", "项目甲", "项目乙"])
    #expect(ConversationGroup.grouped([first, other]).map(\.name) == ["其他会话", "项目甲"])
    #expect(ConversationGroup.grouped([cli, first]).map(\.name) == ["最近", "项目甲"])
    #expect(ConversationGroup.grouped([]).isEmpty)
}

@Test func stableProjectIdentityAndLegacyPaths() {
    var a = row("a", 9, project: "p", name: "桌面项目", path: "/folder")
    a.runState = .running
    a.pendingApprovalCount = 1
    var b = row("b", 9, project: "p", name: "桌面项目", path: "/different")
    b.pendingApprovalCount = 2
    let c = row("c", 8, provider: .codex, project: "p", name: "桌面项目", path: "/folder")
    let d = row("d", 7, project: "q", name: "桌面项目", path: "/folder")
    let legacy = row("legacy", 3, path: "/legacy/最近")
    let groups = ConversationGroup.grouped([legacy, d, c, b, a])
    #expect(groups.map(\.id) == ["antigravity-project:p", "codex-project:p", "antigravity-project:q", "/legacy/最近"])
    #expect(groups.first?.conversations.map(\.id) == ["a", "b"])
    #expect(groups.first?.hasRunning == true)
    #expect(groups.first?.pendingApprovalCount == 3)
    #expect(a.groupDisplayName == "桌面项目")
    #expect(row("fallback", 0, project: "missing", path: "/root/data").groupDisplayName == "data")
}

@Test func migrateCollapsedGroups() {
    let rows = [row("a", 1, project: "p", path: "/same"), row("b", 2, project: "q", path: "/same")]
    let migrated = ConversationGroup.migratedCollapsedIDs(["codex-project:", "/same", "/legacy", "__ungrouped__"], rows: rows)
    #expect(migrated == ["__recent__", "antigravity-project:p", "antigravity-project:q", "/legacy", "__ungrouped__"])
    #expect(ConversationGroup.migratedCollapsedIDs(migrated, rows: rows) == migrated)
}

@Test func windowsFolderLabelsPreserveIdentity() {
    let path = #"C:\Users\Drail\Documents\论文\"#
    let a = row("a", 2, provider: .codex, path: path)
    let b = row("b", 1, provider: .codex, path: #"D:\论文"#)
    #expect(a.groupDisplayName == "论文")
    #expect(a.projectPath == path)
    #expect(ConversationGroup.grouped([a,b]).count == 2)
    #expect(ConversationSummary.folderLabel(#"\\host\share\workspace"#) == "workspace")
    #expect(ConversationSummary.folderLabel(#"/tmp/a\b"#) == #"a\b"#)
    #expect(row("x",1,project:"p",name:"正式项目",path:path).groupDisplayName == "正式项目")
}

@Test func independentQuotaErrorAndLegacyCompatibility() throws {
    let mixed = try JSONDecoder().decode(QuotaUsage.self, from: Data(#"{"available":true,"groups":[],"agyError":"未安装"}"#.utf8))
    #expect(mixed.error == nil)
    #expect(mixed.antigravityError == "未安装")
    let old = try JSONDecoder().decode(QuotaUsage.self, from: Data(#"{"available":false,"groups":[],"error":"旧版错误"}"#.utf8))
    #expect(old.antigravityError == "旧版错误")
}

@Test @MainActor func historyWindowKeepsActiveRows() {
    let store = ApprovalStore()
    store.setHistoryMonths(1)
    let old = row("old", 1)
    var active = row("running", 2)
    active.runState = .running
    store.apply(event: .conversationUpdated(old))
    store.apply(event: .conversationUpdated(active))
    #expect(store.conversations.map(\.id) == ["running"])
    store.setHistoryMonths(0)
    store.apply(event: .conversationUpdated(old))
    #expect(store.conversations.count == 2)
    for months in [1, 3, 6, 12] {
        store.setHistoryMonths(months)
        #expect(store.conversations.map(\.id) == ["running"])
    }
}

@Test func antigravityCliIsSeparateFromDesktopProject() {
    let desktop = row("desktop", 1, project: "project", name: "远程控制", path: "/远程控制")
    var cli = row("cli", 2, project: "project", name: "远程控制", path: "/远程控制")
    cli.agySource = "cli"
    let groups = ConversationGroup.grouped([desktop, cli])
    #expect(groups.map(\.name) == ["远程控制 · CLI", "远程控制"])
    #expect(groups.map { $0.conversations.count } == [1, 1])
}

@Test func cliGroupsSeparateEnginesAndKeepDesktopForks() {
    var desktop = row("root", 8, provider: .codex, project: "p", name: "项目", path: "/app")
    desktop.codexDesktop = true
    var branch = desktop
    branch.id = "fork"
    var cli = desktop
    cli.id = "cli"
    cli.codexDesktop = false
    let claude = row("claude", 4, provider: .claude, path: "/app")
    let deepseek = row("deepseek", 3, provider: .deepseek, path: "/app")
    let groups = ConversationGroup.grouped([branch, cli, desktop, claude, deepseek])
    #expect(groups.count == 4)
    #expect(groups.first { $0.name == "项目" }?.conversations.map(\.id) == ["fork", "root"])
    #expect(Set(groups.map(\.name)) == ["项目", "app · Codex CLI", "app · Claude Code CLI", "app · DeepSeek CLI"])
    #expect(row("old", 2, provider: .codex, project: "").groupDisplayName == "最近")
    #expect(row("no-path", 1, provider: .deepseek).groupDisplayName == "DeepSeek CLI")
}
