# CLAUDE_AND_NATIVE_PLUGINS_SPEC.md — Peer Native Plugins & Claude Code Integration

This specification freezes the shared contracts, file ownership boundaries, security invariants, and verification gates for:
1. Peer native plugins for **Claude Code** (`plugins/claude-code/`) and **Codex** (`plugins/codex/`), alongside the existing **Antigravity** plugin (`plugin/`), so starting ANY of the three agents automatically starts or attaches to the single shared `lan-bridge` daemon with zero parent/child dependency.
2. Claude Code provider (`claude`) support across `lan-bridge`, Apple `Shared`, iOS UI, protocol docs, and automated tests.

> Already implemented & verified in the base snapshot (READ-ONLY for swarm authors):
> - `plugin/sidecars/lan-bridge/src/daemon.mjs` (`probeBridge`, `ensureBridge`, `startAuxProxy`)
> - `plugin/sidecars/lan-bridge/src/claude.mjs` (`ClaudeCode` provider)
> - `plugin/sidecars/lan-bridge/src/{server,conversations,approvals,codex,index,tls}.mjs`
> - `plugin/hooks/ensure-bridge.mjs`
> - `plugin/sidecars/lan-bridge/test/claude.test.mjs` (88/88 Node tests passing)
> - `apple/Shared/Sources/**` and `apple/iOSApp/**` (UI & Shared models updated for `.claude` and `X-Client-Capabilities: deepseek,claude`)

---

## 1. File Ownership Boundaries (Strict — Zero Overlap)

### Global READ-ONLY (Owned by Coordinator — NO Swarm Author May Modify)
- `apple/iOSApp/**`
- `apple/Shared/Sources/**`
- `apple/project.yml`
- `plugin/sidecars/lan-bridge/src/**`
- `plugin/hooks/pre-tool-use.mjs`
- `plugin/hooks/post-tool-use.mjs`
- `plugin/hooks/stop.mjs`
- `plugin/hooks/ensure-bridge.mjs`
- `plugin/hooks/run-node.sh`
- `plugin/mcp/**`
- `docs/CLAUDE_AND_NATIVE_PLUGINS_SPEC.md`

### Worker 1: `claude-plugin-author`
Owned paths:
- `plugins/claude-code/**`
- `plugin/hooks/claude-hook.mjs`
- `plugin/sidecars/lan-bridge/test/claude-plugin.test.mjs`

### Worker 2: `codex-plugin-author`
Owned paths:
- `plugins/codex/**`
- `plugin/hooks/codex-hook.mjs`
- `plugin/sidecars/lan-bridge/test/codex-plugin.test.mjs`
- `scripts/install-native-plugins.sh`

### Worker 3: `apple-shared-author`
Owned paths:
- `apple/Shared/Tests/AntigravityRemoteSharedTests/ClaudeProviderTests.swift`
- `docs/PROTOCOL.md`
- `README.md`

### Worker 4: `flagship-verifier` (`role: "verifier"`, read-only)
Audits all author diffs against this spec, security invariants, and TDD defect gates.

---

## 2. Shared Runtime & IPC Contracts

### 2.1 Shared Single-Instance Daemon (`lan-bridge`)
- Runtime file path: `process.env.AGY_REMOTE_RUNTIME_PATH` or `join(dataDirectory(), 'runtime.json')` where `dataDirectory()` defaults to `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data`.
- `plugin/hooks/ensure-bridge.mjs` exports `runEnsureBridge()` and can be invoked via `node <path>/ensure-bridge.mjs` (or wrapped with `run-node.sh`).
- It probes `POST http://127.0.0.1:<ipcPort>/internal/ping` with `x-bridge-ipc-secret`. If alive, returns immediately (`{}`); otherwise acquires an atomic lock (`bridge-start.lock`), spawns `lan-bridge/src/index.mjs` detached (`stdio: 'ignore'`, `unref()`), waits up to 4.5s for `/internal/ping`, and prints `{}` — **never blocking agent session startup** on failure.

### 2.2 Hook IPC Endpoints on `lan-bridge`
All hook adapters post JSON to `http://127.0.0.1:<ipcPort>` using `postIpc(path, payload, timeoutMs)` from `plugin/hooks/pre-tool-use.mjs`:
- `POST /internal/hooks/pre-tool-use`
  - Request payload:
    ```json
    {
      "provider": "claude" | "codex",
      "conversationId": "claude:<session_id>" | "codex:<session_id>",
      "cwd": "/abs/working/dir",
      "workspacePaths": ["/abs/working/dir"],
      "toolCall": { "name": "<tool_name>", "args": { ... } }
    }
    ```
  - Response: `{ "decision": "allow" | "deny" | "ask", "reason": "..." }`
  - Note: `approvals.mjs` only applies Antigravity's `respectHostTurboMode` when `!hook.provider || hook.provider === 'antigravity'`.
- `POST /internal/hooks/post-tool-use`
  - Request payload: `{ provider, conversationId, cwd, toolCall: { name, args }, error? }`
  - Response: `204 No Content`
- `POST /internal/hooks/stop`
  - Request payload: `{ provider, conversationId, cwd, terminationReason, summary?, error?, fullyIdle: true }`
  - Response: `204 No Content`

---

## 3. Claude Code Native Plugin Specification (`claude-plugin-author`)

### 3.1 Plugin Directory Layout (`plugins/claude-code/`)
- `.claude-plugin/plugin.json`:
  - Valid Claude Code plugin manifest (`name`: `"antigravity-lan-remote"`, `displayName`: `"LAN Remote Control"`, `version`: `"0.2.0"`, `description`, `hooks`: `"./hooks/hooks.json"`, `mcpServers` or `.mcp.json`).
- `hooks/hooks.json`:
  - Uses standard Claude Code hooks schema (`{ "hooks": { "SessionStart": [...], "PreToolUse": [...], "PostToolUse": [...], "Stop": [...] } }`).
  - Commands MUST be self-locating or use `${CLAUDE_PLUGIN_ROOT}` and invoke our node resolver wrapper (`hooks/run-node.sh` or directly resolve node across `PATH`, Homebrew, `nvm`, `volta`, `fnm`) so they work even when `nvm` is not on default `PATH`.
  - IMPORTANT: The plugin folder may be installed either as a symlink/path pointing inside this repo OR copied into `~/.claude/plugins/...`. Therefore `plugins/claude-code/hooks/` must cleanly resolve the shared bridge scripts via an env override (`AGY_REMOTE_BRIDGE_ROOT`), relative repo path (`../../..`), or fallback symlink/pointer file (`~/.gemini/config/plugins/antigravity-lan-remote`), never crashing if moved!
- `.mcp.json` (and/or `mcpServers` in `.claude-plugin/plugin.json`):
  - Exposes `lan-remote` (`ask_remote_user`) pointing to the shared MCP runner.
- `hooks/run-hook.sh` (executable `0755`): lightweight POSIX `sh` launcher resolving `node` (same pattern as `plugin/hooks/run-node.sh`), locating `claude-hook.mjs` / `ensure-bridge.mjs` reliably, and printing safe JSON fallback on missing Node (`PreToolUse` -> `ask` format, others -> `{}`).

### 3.2 `plugin/hooks/claude-hook.mjs` Adapter Contract
- Zero external dependencies (`node:fs`, `node:path`, `node:url`, imports `postIpc` from `./pre-tool-use.mjs` and `ensureBridge` from `../sidecars/lan-bridge/src/daemon.mjs`).
- Accepts CLI arg: `session-start` | `pre-tool-use` | `post-tool-use` | `stop`.
- Exports pure testable helper functions:
  - `normalizeClaudeHookInput(eventName, rawInput)` -> normalized IPC payload (`provider: 'claude'`, `conversationId: rawInput.session_id ? 'claude:' + rawInput.session_id : ''`, `toolCall: { name: rawInput.tool_name, args: rawInput.tool_input ?? {} }`, `cwd: rawInput.cwd ?? ''`, `workspacePaths: rawInput.cwd ? [rawInput.cwd] : []`).
  - `formatClaudePreToolOutput(bridgeReply)` -> **Claude Code official PreToolUse JSON schema**:
    ```json
    {
      "hookSpecificOutput": {
        "hookEventName": "PreToolUse",
        "permissionDecision": "allow" | "deny" | "ask",
        "permissionDecisionReason": "..."
      }
    }
    ```
- **Security Invariant (MANDATORY)**:
  - If stdin is malformed, `lan-bridge` is unreachable, IPC times out, or `bridgeReply.decision` is not in `['allow', 'deny', 'ask']`, `pre-tool-use` MUST fail-safe to `permissionDecision: "ask"` (NEVER `"allow"`!).
  - `session-start` ensures bridge is running (`ensureBridge()`), swallows errors, outputs `{}` and exits `0`.
  - `post-tool-use` and `stop` fire-and-forget with short timeout (`2000ms`), swallow errors, output `{}` and exit `0`.

---

## 4. Codex Native Plugin & Installer Specification (`codex-plugin-author`)

### 4.1 Plugin Directory Layout (`plugins/codex/`)
- `.codex-plugin/plugin.json`:
  - Matches Codex plugin schema verified on host (`name`, `version`, `description`, `author`, `skills`: `"./skills/"`, `interface`: `{ displayName, shortDescription, longDescription, developerName, category, capabilities }`).
- `hooks/hooks.json`:
  - Registers `SessionStart` (runs `ensure-bridge` to launch/reuse shared `lan-bridge` daemon), `PostToolUse` (reports tool completion), and `Stop` (if supported by Codex hooks runtime, reports task stop for Bark/iOS notification).
  - Uses `${CLAUDE_PLUGIN_ROOT}` / self-locating `run-hook.sh` (verified on host: Codex plugin hooks support `${CLAUDE_PLUGIN_ROOT}` and relative paths, and `run-hook.sh` also uses `dirname "$0"` so it works even without env vars!).
- `.mcp.json` (and/or MCP config doc): exposes `lan-remote` (`ask_remote_user`).
- `skills/lan-remote/SKILL.md`: concise skill instructing Codex when & how to use `ask_remote_user` in remote mode.

### 4.2 `plugin/hooks/codex-hook.mjs` Adapter Contract
- Zero external dependencies; exports pure testable helpers:
  - `normalizeCodexHookInput(eventName, rawInput)` -> normalizes Codex hook payloads (`session_id` / `thread_id` / `conversation_id` -> `conversationId: 'codex:' + rawId`, `provider: 'codex'`, `toolCall: { name, args }`, `cwd`).
  - `formatCodexPreToolOutput(bridgeReply)` -> fail-safe `{ decision: 'allow' | 'deny' | 'ask', reason }` (always defaults to `'ask'` on error/unreachable).
- Accepts CLI arg: `session-start` | `pre-tool-use` | `post-tool-use` | `stop`.
- Never blocks startup or crashes Codex on bridge unavailability.

### 4.3 Installer Script (`scripts/install-native-plugins.sh`)
- Executable POSIX `sh` or `bash` (`set -eu`), zero destructive overwrites!
- Flags: `--all` (default), `--claude`, `--codex`, `--antigravity`, `--dry-run`, `--uninstall`, `--home <dir>` (for hermetic testing!).
- Behavior:
  - Always creates timestamped backup (`*.bak.<ts>`) before modifying any existing config file.
  - **Claude Code**: installs/symlinks `plugins/claude-code` cleanly and registers/enables it (or provides `--plugin-dir` / `~/.claude/settings.json` hook/plugin wiring without clobbering existing keys). Let's make sure the script supports registering the plugin via `claude` local plugin/marketplace or clean non-destructive `~/.claude/settings.json` hooks merge + `AGY_REMOTE_BRIDGE_ROOT` persistence so it works immediately in every `claude` session without manual steps!
  - **Codex**: installs/symlinks `plugins/codex` under `$HOME/.codex/plugins/cache/local-plugins/antigravity-lan-remote/<version>` (matching host Codex local-plugins convention) and configures non-destructive hooks/MCP if requested, without breaking existing `~/.codex/config.toml`.
  - **Antigravity**: preserves existing symlink `~/.gemini/config/plugins/antigravity-lan-remote` if already configured (prints status instead of overwriting a user symlink unless requested).

---

## 5. Apple Shared Tests & Documentation Specification (`apple-shared-author`)

### 5.1 `apple/Shared/Tests/AntigravityRemoteSharedTests/ClaudeProviderTests.swift`
- Swift Testing (`import Testing`, `@Test`, `#expect`) matching `CodexProviderTests.swift`:
  - `AgentProvider.claude` raw value `"claude"` encode/decode roundtrip + `ConversationSummary(provider: .claude).effectiveProvider == .claude`.
  - `BridgeStatus` decodes `claudeAvailable: true` / `false` / `nil`.
  - `AvailableModels` decodes `claude` array and falls back via `effectiveClaude` when omitted or empty.
  - `LanBridgeClient` sends `X-Client-Capabilities: deepseek,claude` on authenticated HTTP & WebSocket requests (verify via mock transport or `authenticatedRequest`).
  - `ApprovalStore` updates `claudeAvailable` from `BridgeStatus` and resets it on disconnect.

### 5.2 `docs/PROTOCOL.md` & `README.md`
- `docs/PROTOCOL.md`:
  - Document `provider: "claude"` and `claude:<sessionUuid>` ID namespace.
  - Document `claudeAvailable` in `GET /api/v1/status` and `GET /api/v1/local/overview`.
  - Document `X-Client-Capabilities` (`deepseek,claude`) backward-compatibility gating.
  - Document `GET /api/v1/models` `claude` field and `POST /api/v1/conversations` `provider: "claude"` + `permissionMode` allowlist (`default | acceptEdits | plan | dontAsk`).
  - Document `POST /internal/ping` single-instance daemon liveness probe and `provider` field on `/internal/hooks/*`.
- `README.md`:
  - Document Claude Code support and the peer native plugin architecture ("3 peer native plugins + 1 shared single-instance `lan-bridge` daemon"), plus usage of `scripts/install-native-plugins.sh`.

---

## 6. Verification Split
- **Inside Swarm Worktrees (GPT workers)**:
  - `claude-plugin-author`: `node --test plugin/sidecars/lan-bridge/test/claude-plugin.test.mjs plugin/sidecars/lan-bridge/test/claude.test.mjs`
  - `codex-plugin-author`: `node --test plugin/sidecars/lan-bridge/test/codex-plugin.test.mjs plugin/sidecars/lan-bridge/test/claude.test.mjs` + `sh -n scripts/install-native-plugins.sh`
  - `apple-shared-author`: inspect Swift syntax & run `swift test` if Seatbelt permits (else note for host).
- **On Host (Coordinator / Antigravity)**:
  - Full Node suite: `./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs`
  - Full Swift Shared suite: `(cd apple/Shared && swift test)`
  - Full iOS Xcode build: `xcodebuild -project apple/AntigravityLANRemote.xcodeproj -scheme AntigravityRemoteiOS -xcconfig apple/Local.xcconfig -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build`
  - Sync `plugin/` to `~/agent-skills/plugins/antigravity-lan-remote/` and run real local verification.
