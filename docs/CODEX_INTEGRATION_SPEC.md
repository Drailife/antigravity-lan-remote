# CODEX_INTEGRATION_SPEC.md — Unified Codex + Antigravity Remote Control Contract

This specification freezes the architecture, file ownership, JSON/API schemas, security invariants, and verification plan for integrating local OpenAI **Codex** (`codex-cli` + `~/.codex/sessions/`) into `antigravity-lan-remote` alongside Antigravity, accessible over both LAN and the isolated VPS HTTPS remote channel (`127.0.0.1:18766`).

---

## 1. File Ownership Boundaries

### READ-ONLY (Owned by Antigravity — Codex MUST NOT modify)
- `docs/**`, `SPEC.md`, `AGENTS.md`, `README.md`
- `plugin/plugin.json`, `plugin/hooks.json`, `plugin/mcp_config.json`, `plugin/rules/AGENTS.md`
- `plugin/sidecars/lan-bridge/src/ui/**`
- `apple/project.yml`, `apple/iOSApp/**`, `apple/WatchApp/**`, `apple/WatchComplications/**`
- `scripts/**`

### Codex-Owned Files
1. **Mac Sidecar & Tests (Node.js ESM, zero external npm dependencies)**:
   - `plugin/sidecars/lan-bridge/src/codex.mjs` (new)
   - `plugin/sidecars/lan-bridge/src/conversations.mjs` (compose Codex alongside Antigravity)
   - `plugin/sidecars/lan-bridge/src/server.mjs` (wire `POST /api/v1/conversations` options, `POST /api/v1/conversations/:id/cancel`, `codexAvailable` status field)
   - `plugin/sidecars/lan-bridge/test/codex.test.mjs` (new comprehensive unit & integration tests)
2. **Apple Shared Swift Package & Tests (Swift 6 strict concurrency)**:
   - `apple/Shared/Sources/AntigravityRemoteShared/Models.swift`
   - `apple/Shared/Sources/AntigravityRemoteShared/LanBridgeClient.swift`
   - `apple/Shared/Sources/AntigravityRemoteShared/ApprovalStore.swift`
   - `apple/Shared/Tests/AntigravityRemoteSharedTests/*.swift` (add `CodexProviderTests.swift`)

---

## 2. Part A: Mac Sidecar Codex Integration (`codex.mjs`, `conversations.mjs`, `server.mjs`)

### 2.1 Provider Identification & Conversation ID Namespacing
- Every `ConversationSummary` includes `provider`: `'antigravity' | 'codex'`.
  - Existing Antigravity conversations set `provider: 'antigravity'` and keep their native UUIDs.
  - Codex conversations set `provider: 'codex'` and use prefixed ID `codex:<sessionUuid>` (never colliding with Antigravity UUIDs).
- `BridgeStatus` (`GET /api/v1/status`) and `GET /api/v1/local/overview` include `codexAvailable: boolean` (true when a runnable `codex` binary was found).

### 2.2 Codex Binary Discovery (`findCodexBin`)
Resolve in order (first executable file wins):
1. Explicit `options.codexBin`
2. `process.env.AGY_REMOTE_CODEX_BIN`
3. `codex` found via `process.env.PATH`
4. `/opt/homebrew/bin/codex`
5. `/usr/local/bin/codex`
6. `join(homedir(), '.codex/packages/app-server-daemon/current/bin/codex')`

If no binary is found, monitoring of `~/.codex/sessions/` STILL works read-only (`codexAvailable: false`), and remote `createConversation` / `sendMessage` for Codex throws `503 CODEX_UNAVAILABLE`.

### 2.3 Rollout Discovery, Live Tailing & Filtering (`~/.codex`)
Default directory: `options.codexDir ?? process.env.CODEX_HOME ?? join(homedir(), '.codex')`.
- **Session Index**: Parse `<codexDir>/session_index.jsonl` (re-read when mtime/size changes). Map `id -> thread_name` (last line wins per `id`).
- **Rollout Scanning**:
  - Recursively discover `*.jsonl` under `<codexDir>/sessions/`.
  - Sort by `mtimeMs` descending and tail at most `maxSessions` (default `40`) recent rollout files to keep memory and startup latency bounded.
  - Watch `<codexDir>/sessions` recursively when supported + poll every `1500ms` (with `.unref()`).
- **Noise Filtering**:
  - Skip rollouts whose `session_meta.payload.source === 'subagent'`.
  - Skip rollouts whose `session_index` `thread_name === 'Guardian review'`.
  - Skip rollouts whose `session_meta.payload.id` differs from `session_meta.payload.session_id` (internal child/guardian review) when no `UserMessage` exists.
  - Only publish a summary into the visible conversation list once the rollout contains at least one `UserMessage` or `AgentMessage` (or was explicitly created via `createConversation`).
- **Rollout Line Parsing** (avoid duplicates by parsing `event_msg` items, NOT `response_item` assistant/user mirrors):
  - `type === 'session_meta'`: capture `id` (`payload.id ?? payload.session_id`), `sessionId` (`payload.session_id`), `cwd` (`payload.cwd`), `source` (`payload.source`).
  - `type === 'turn_context'`: update `projectPath` from `payload.cwd` when non-empty string.
  - `type === 'event_msg'`:
    - `payload.type === 'task_started'`: mark `runState = 'running'`.
    - `payload.type === 'task_complete'`: mark `runState = 'idle'`; when NOT part of the initial startup backfill (`initialScan === false`), emit `task.stopped` with `{ conversationId: 'codex:' + sessionId, title, terminationReason: 'completed', error: null, summary: redact(payload.last_agent_message || lastText).slice(0, 240) }`.
    - `payload.type === 'turn_aborted'`: mark `runState = 'idle'`; when `initialScan === false`, emit `task.stopped` with `terminationReason: 'aborted'`, `error: redact(payload.reason || 'Turn aborted')`.
    - `payload.type === 'item_completed'` (`const item = payload.item`):
      - `item.type === 'UserMessage'`: extract joined text from `item.content` (`entry.text` for `{ type: 'text' | 'input_text' }`), redact, emit `{ id: item.id || 'cdx_' + offset, conversationId, role: 'user', kind: 'text', text, toolName: null, toolStatus: null, timestamp }`.
      - `item.type === 'AgentMessage'`: extract joined text from `item.content` (`entry.text` for `{ type: 'Text' | 'text' | 'output_text' }`), redact, emit `{ id: item.id || 'cdx_' + offset, conversationId, role: 'assistant', kind: 'text', text, toolName: null, toolStatus: null, timestamp }`.
      - `item.type === 'CommandExecution'`: summarize command from `item.parsed_cmd?.[0]?.cmd` or `item.command` (array joined, stripping leading `/bin/zsh -lc ` or `/bin/sh -lc `), emit `{ id: item.id || 'cdx_' + offset, conversationId, role: 'tool', kind: 'tool_call', text: '执行命令: ' + redact(singleLine(cmd)).slice(0, 120), toolName: 'run_command', toolStatus: item.status ?? null, timestamp }`.
      - `item.type === 'FileChange'`: extract basenames of `Object.keys(item.changes ?? {})`, emit `{ id: item.id || 'cdx_' + offset, conversationId, role: 'tool', kind: 'tool_call', text: '已修改 ' + basenames.map(redact).join(', ').slice(0, 120), toolName: 'edit_file', toolStatus: 'completed', timestamp }`.
      - Ignore `Reasoning`, `token_count`, `developer` messages, and raw `response_item` duplicates.
- **Initial Startup Stale Running Guard**:
  - During the initial `scan()` on bridge startup (`initialScan === true`), if a rollout saw `task_started` without a subsequent `task_complete`/`turn_aborted`, set `runState = 'idle'` if the file's `mtimeMs` is older than `staleRunningMs` (default `5 * 60 * 1000`) and it is not in `activeRuns`.

### 2.4 Non-Blocking Remote Codex Execution & Security Guardrails
1. **Allowed Parameters & Validation**:
   - `POST /api/v1/conversations` accepts `{ prompt, title?, provider?, cwd?, model?, sandbox? }`:
     - `provider`: omitted or `'antigravity'` -> existing Antigravity flow; `'codex'` -> Codex flow; any other value -> `400 INVALID_REQUEST`.
     - `sandbox`: omitted or `'workspace-write'` -> `'workspace-write'`; `'read-only'` -> `'read-only'`; ANY other value (including `'danger-full-access'` or bypass flags) -> `400 INVALID_REQUEST`! **NEVER pass `--dangerously-bypass-approvals-and-sandbox`**.
     - `model`: optional; if provided must match `/^[a-zA-Z0-9._:-]{1,80}$/`, else `400 INVALID_REQUEST`.
     - `cwd`: optional; if provided must be a non-empty string pointing to an existing directory (verified via `statSync().isDirectory()`), else `400 INVALID_REQUEST`. When omitted, fall back to `options.defaultCwd` if valid directory, else `homedir()`.
   - `POST /api/v1/conversations/:id/messages` (for `id` starting with `'codex:'`):
     - Validate raw session ID after `'codex:'` matches `/^[a-zA-Z0-9_-]{8,80}$/`.
     - Require `id` exists in `codex.summaries` (else `404 CONVERSATION_NOT_FOUND`).
     - Reject with `409 CONVERSATION_BUSY` if `activeRuns.has(id)`.
     - Require non-empty `text` string (else `400 INVALID_REQUEST`).
   - `POST /api/v1/conversations/:id/cancel`:
     - Allowed for authenticated device (`Bearer`) or local admin on BOTH `lan` and `remote` listeners (still blocked for unauthenticated requests).
     - If `activeRuns.has(id)`: send `SIGTERM` to the spawned child process, set `runState = 'cancelling'`, emit `conversation.updated`, and return `{ ok: true, conversationId: id, cancelled: true }`.
     - Otherwise throw `409 NOT_CANCELLABLE` (`'Only active remote-started Codex tasks can be cancelled'`).
2. **Spawn Behavior (Zero Shell Injection, Non-Blocking HTTP Return)**:
   - Always use `spawn(codexBin, args, { cwd, stdio: ['pipe', 'pipe', 'pipe'], env })` — **NEVER** `shell: true`.
   - Always pass the user prompt via `child.stdin` (using `-` prompt argument) and immediately `child.stdin.end()`.
   - **New Codex Task**:
     - Args: `['exec', '--json', '--color', 'never', '-s', sandbox, '--skip-git-repo-check', '-C', resolvedCwd, ...(model ? ['-m', model] : []), '-']`
     - Await up to `startTimeoutMs` (default `12000ms`) for stdout JSONL line `{"type":"thread.started","thread_id":"..."}` (or early error/exit):
       - Once `thread_id` is received: register `conversationId = 'codex:' + thread_id` in `activeRuns`, immediately upsert summary `{ id: conversationId, provider: 'codex', title: title || firstLine(prompt), projectPath: resolvedCwd, runState: 'running', lastMessagePreview: redact(prompt).slice(0, 240), updatedAt: now }` and return `{ ok: true, conversationId, provider: 'codex' }` while the process continues running in background!
       - If process exits non-zero or errors before `thread.started`, throw `503 CODEX_UNAVAILABLE` with redacted stderr snippet.
       - If `startTimeoutMs` elapses while child is still alive without `thread.started`, keep child alive (or wait — kill if stuck? Better: keep clean and return `{ ok: true, provider: 'codex', pending: true }` or kill? Killing avoids orphan runaway process; wait — if OpenAI API takes 13s on first byte, killing at 12s would abort a valid start! So if still alive at `startTimeoutMs`, return `{ ok: true, provider: 'codex', pending: true }` and attach the `thread.started` handler to register it as soon as it arrives!).
   - **Follow-up Message (`sendMessage`)**:
     - Args: `['exec', 'resume', '--all', '--json', '--skip-git-repo-check', rawSessionId, '-']`
     - Use the session's known `projectPath` as `spawn` `cwd` (if it still exists as a directory), else `homedir()`.
     - Register in `activeRuns` immediately, set `runState = 'running'`, emit `conversation.updated`, wait briefly (`150ms` or `spawn` event) to catch immediate `ENOENT` / early crash, then return `{ ok: true, conversationId: id, provider: 'codex' }` while running in background!
   - **Background Completion & Error Handling**:
     - On child `close(code, signal)`:
       - Remove from `activeRuns`.
       - Trigger an immediate `scan()` so any final rollout lines are ingested.
       - If the session is still marked `running` or `cancelling` (e.g., killed/crashed before writing `task_complete`), set `runState = 'idle'`, and if `code !== 0 && !wasCancelled`, append a redacted error `TranscriptItem` (`role: 'system', kind: 'error'`) and emit `task.stopped` with `error`.

---

## 3. Part B: Apple Shared Swift Package (`apple/Shared`)

### 3.1 `Models.swift`
- Add:
  ```swift
  public enum AgentProvider: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
      case antigravity
      case codex
  }
  ```
- Extend `ConversationSummary`:
  - Add optional `public var provider: AgentProvider?` (default `nil` in `init` for full backward compatibility with legacy JSON and existing call sites).
  - Add computed `public var effectiveProvider: AgentProvider { provider ?? .antigravity }`.
- Extend `BridgeStatus`:
  - Add optional `public var codexAvailable: Bool?` (default `nil` in `init`).

### 3.2 `LanBridgeClient.swift`
- Extend `createConversation`:
  ```swift
  @discardableResult
  public func createConversation(
      prompt: String,
      title: String? = nil,
      provider: AgentProvider? = nil,
      cwd: String? = nil,
      sandbox: String? = nil
  ) async throws -> String?
  ```
  - Encodes `prompt`, plus optional `title`, `provider` (`provider.rawValue`), `cwd`, `sandbox` in `POST /api/v1/conversations`.
  - Decodes optional `conversationId` from response JSON and returns it.
- Add `cancelConversation`:
  ```swift
  public func cancelConversation(id: String) async throws
  ```
  - Calls `POST /api/v1/conversations/<id>/cancel` with empty JSON object `{}`.

### 3.3 `ApprovalStore.swift`
- Add `public var codexAvailable: Bool = false` (reset to `false` in `reset()`, updated in `refreshAll()` from `status.codexAvailable ?? false`).
- Extend `createConversation`:
  ```swift
  public func createConversation(
      prompt: String,
      title: String? = nil,
      provider: AgentProvider? = nil,
      cwd: String? = nil,
      sandbox: String? = nil
  ) async -> Bool
  ```
- Add `cancelConversation`:
  ```swift
  public func cancelConversation(id: String) async -> Bool
  ```
- Note: Do NOT break any existing `ApprovalStore` method signatures or tests.

---

## 4. Verification Strategy

- **Mac Sidecar Tests (`plugin/sidecars/lan-bridge/test/codex.test.mjs`)**:
  - Rollout parsing: `session_meta`, `turn_context`, `UserMessage`, `AgentMessage`, `CommandExecution`, `FileChange`, deduplication against `response_item` mirrors, secret redaction, `session_index.jsonl` title resolution.
  - Noise filtering: ignores `Guardian review`, `subagent`, and empty rollouts; stale historical running rollout (>5 min) initializes as `idle`.
  - Lifecycle: live `task_started` -> `running`, live `task_complete` -> `idle` + emits `task.stopped` (while initial startup scan does NOT emit spurious `task.stopped`).
  - Remote execution: `POST /api/v1/conversations` with `provider: "codex"` spawns mock `codex`, returns `codex:<thread_id>` on `thread.started` without waiting for exit; rejects invalid `sandbox` (`danger-full-access`), invalid `cwd`, invalid `model` with `400`.
  - Follow-up & cancellation: `POST /api/v1/conversations/codex:<id>/messages` spawns `codex exec resume`, returns `409 CONVERSATION_BUSY` on concurrent send, `POST /api/v1/conversations/codex:<id>/cancel` sends `SIGTERM` and marks `cancelling` -> `idle`.
  - Remote isolated listener (`kind = 'remote'`): verifies Bearer-authenticated Codex `createConversation`, `sendMessage`, `cancel`, `conversations`, and `transcript` all work over the isolated remote port while unauthenticated calls stay blocked (`401`/`403`).
- **Apple Shared Tests (`apple/Shared/Tests/AntigravityRemoteSharedTests/CodexProviderTests.swift`)**:
  - Legacy `ConversationSummary` & `BridgeStatus` decoding without `provider`/`codexAvailable` defaults cleanly (`.antigravity`, `nil`).
  - `ConversationSummary` with `"provider": "codex"` decodes as `.codex`.
  - `LanBridgeClient.createConversation(prompt:provider:cwd:sandbox:)` encodes exact JSON body and returns `conversationId`.
  - `LanBridgeClient.cancelConversation(id:)` posts to `/api/v1/conversations/codex:<id>/cancel` and never retries on network error.
  - `ApprovalStore` propagates `codexAvailable`, `createConversation`, and `cancelConversation`.
- **Host Verification (Antigravity)**:
  - `./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs`
  - `cd apple/Shared && swift test`
  - `cd apple && xcodebuild -project AntigravityLANRemote.xcodeproj -scheme AntigravityRemoteiOS -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`
