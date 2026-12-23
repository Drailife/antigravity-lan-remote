import Foundation
import Testing
import AntigravityRemoteShared

@Test func perComputerAgentPreferences() throws {
    let mac = HostProfile(id: "mac", hostName: "Mac", lanHost: "localhost", port: 1,
                          deviceId: "device", deviceToken: "test", useTLS: true)
    var pc = mac
    pc.id = "pc"
    var prefs = AgentPreferences()
    prefs.preferred = .codex
    prefs.cli.insert(.codex)
    prefs.setEnabled(false, for: .antigravity)
    pc.agentPreferences = prefs
    let profiles = try JSONDecoder().decode([HostProfile].self, from: JSONEncoder().encode([mac, pc]))
    #expect(profiles[0].agentPreferences == nil)
    #expect(profiles[1].agentPreferences == prefs)
    #expect(prefs.defaultProvider == .codex)
    prefs.setEnabled(false, for: .codex)
    #expect(prefs.enabled == [.deepseek, .claude])
    prefs.setEnabled(false, for: .claude)
    prefs.setEnabled(false, for: .deepseek)
    #expect(prefs.enabled == [.deepseek])
    #expect(prefs.defaultProvider == .deepseek)
    prefs.setEnabled(true, for: .codex)
    #expect(prefs.cli.contains(.codex))
    #expect(prefs.defaultProvider == .deepseek)
}
