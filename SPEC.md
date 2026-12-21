# SPEC.md — Antigravity LAN Remote Implementation Contract

This contract freezes exact file ownership, module boundaries, API/WebSocket/IPC schemas, invariants, and verification strategy for `codex-collab` execution across Phases 1–4. It strictly conforms to [`docs/PROTOCOL.md`](./docs/PROTOCOL.md), [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md), [`docs/IOS_WATCH_SPEC.md`](./docs/IOS_WATCH_SPEC.md), and [`docs/IMPLEMENTATION_PLAN.md`](./docs/IMPLEMENTATION_PLAN.md).

---

## 1. File Ownership Boundaries

### READ-ONLY (Owned by Antigravity — Codex MUST NOT modify)
- `docs/**`, `AGENTS.md`, `README.md`, `SPEC.md`
- `plugin/plugin.json`, `plugin/hooks.json`, `plugin/mcp_config.json`, `plugin/rules/AGENTS.md`
- `plugin/hooks/run-node.sh`, `plugin/sidecars/lan-bridge/run-bridge.sh`, `plugin/sidecars/lan-bridge/sidecar.json`, `plugin/sidecars/lan-bridge/package.json`, `plugin/mcp/run-mcp.sh`
- `plugin/sidecars/lan-bridge/src/ui/**` (`index.html`, `styles.css`, `qr.js`, `app.js`)
- `scripts/install-plugin.sh`, `scripts/uninstall-plugin.sh`
- `apple/project.yml`, `apple/iOSApp/**`, `apple/WatchApp/**`, `apple/WatchComplications/**`

### Codex-Owned: Part A — Mac Sidecar, Hooks, MCP & Tests (Phase 1 & Phase 4)
- `plugin/sidecars/lan-bridge/src/auth.mjs`
- `plugin/sidecars/lan-bridge/src/approvals.mjs`
- `plugin/sidecars/lan-bridge/src/conversations.mjs`
- `plugin/sidecars/lan-bridge/src/notifications.mjs`
- `plugin/sidecars/lan-bridge/src/questions.mjs`
- `plugin/sidecars/lan-bridge/src/bonjour.mjs`
- `plugin/sidecars/lan-bridge/src/ws-server.mjs`
- `plugin/sidecars/lan-bridge/src/tls.mjs` (optional self-signed TLS / SHA-256 fingerprint helper)
- `plugin/sidecars/lan-bridge/src/server.mjs`
- `plugin/sidecars/lan-bridge/src/index.mjs`
- `plugin/hooks/pre-tool-use.mjs`
- `plugin/hooks/post-tool-use.mjs`
- `plugin/hooks/stop.mjs`
- `plugin/mcp/server.mjs`
- `plugin/sidecars/lan-bridge/test/*.test.mjs`

### Codex-Owned: Part B — Apple Shared Swift Package & Tests (Phase 2 & Phase 3)
- `apple/Shared/Package.swift`
- `apple/Shared/Sources/AntigravityRemoteShared/**`
- `apple/Shared/Tests/AntigravityRemoteSharedTests/**`

---

## 2. Part A Contract: Mac Sidecar, Hooks & MCP (Node.js ESM, Zero External Dependencies)

All backend code MUST use Node.js built-in modules only (`node:http`, `node:https`, `node:crypto`, `node:fs`, `node:fs/promises`, `node:path`, `node:os`, `node:child_process`, `node:net`, `node:url`, `node:test`, `node:assert/strict`) so `node --test` and Antigravity runtime work 100% offline with zero `npm install`.

### 2.1 Runtime Paths & Configuration
- `dataDir`: `process.env.ANTIGRAVITY_EXECUTABLE_DATA_DIR` or `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data`
- `runtimePath`: `process.env.AGY_REMOTE_RUNTIME_PATH` or `path.join(dataDir, 'runtime.json')`
  - Written atomically with mode `0o600`: `{ pid, bridgeId, hostName, ipcHost: "127.0.0.1", ipcPort, ipcSecret, lanPort, webUiPort, tlsEnabled, tlsFingerprint, startedAt }`
  - Removed cleanly on `SIGINT`/`SIGTERM`/graceful close (only if `pid === process.pid`).
- Ports:
  1. **Internal IPC server**: bound strictly to `127.0.0.1:0` (ephemeral port unless `ipcPort` option given in tests). Requires header `X-Bridge-IPC-Secret: <ipcSecret>` with timing-safe comparison.
  2. **LAN HTTP + WS + UI server**: bound to `AGY_REMOTE_LAN_HOST || '0.0.0.0'`, port `Number(AGY_REMOTE_LAN_PORT || 18765)` (supports `0` in tests). Serves REST API, `/ws`, and static UI (`/`, `/ui/*`).
  3. **Optional Aux Pane Web Port**: if `ANTIGRAVITY_SIDECAR_WEB_PORT` is set and differs from LAN port, also start a loopback-only HTTP + WS server on `127.0.0.1:${ANTIGRAVITY_SIDECAR_WEB_PORT}` delegating to the same handler so Antigravity Aux Pane loads `/` immediately.
  4. **Optional LAN TLS (Phase 4)**: if `AGY_REMOTE_TLS=1` (or `tlsCertPath` + `tlsKeyPath` provided), serve LAN over `node:https` and expose `tlsEnabled: true` and `tlsFingerprint` (SHA-256 hex of DER cert) in `/api/v1/health` and `/api/v1/local/overview`.

### 2.2 Security & Private Network Enforcement (`auth.mjs`)
- **Private IP check** (enabled by default; configurable via `allowPublicNetwork: false`):
  - Normalize IPv4-mapped IPv6 (`::ffff:192.168.1.5` -> `192.168.1.5`).
  - Allow: `127.0.0.0/8`, `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10` (Tailscale CGNAT), `::1`, `fc00::/7`, `fe80::/10`.
  - Reject non-private remote IPs with `403` and `{ error: { code: "FORBIDDEN_NETWORK", message: "...", details: {} } }`.
- **Loopback-only check** for `/api/v1/local/*`:
  - Only `127.0.0.1`, `::1`, `::ffff:127.0.0.1` allowed; otherwise `403 FORBIDDEN_NETWORK`.
- **Pairing code (`startPairing`)**:
  - 6-digit numeric string (`crypto.randomInt(0, 1_000_000).toString().padStart(6, '0')`).
  - Expires after `120_000` ms (`pairTtlMs` injectable for tests).
  - Max `5` failed attempts -> immediately locked/invalidated (`429 PAIR_CODE_LOCKED`).
  - Expired -> `400 PAIR_CODE_EXPIRED`. Wrong code -> `400 PAIR_CODE_INVALID`. No active session -> `400 PAIR_CODE_EXPIRED`.
  - QR payload: `agyremote://pair?host=<primaryLanIp>&port=<lanPort>&code=<code>&fp=<bridgeId>` (plus `&tls=<sha256>` when TLS enabled).
  - Successful `POST /api/v1/pair`: consumes the pairing code (single-use), generates 32-byte hex `deviceToken`, stores only `sha256(deviceToken)` in `devices.json` (atomic write, mode `0o600`), returns `{ deviceId, deviceToken, bridgeId, hostName }`.
- **Bearer Auth**:
  - Timing-safe hash comparison against non-revoked devices in `devices.json`.
  - Invalid or revoked token -> `401 UNAUTHORIZED`.
  - Revoking a device (`DELETE /api/v1/devices/:deviceId` or `/api/v1/local/devices/:deviceId`) immediately closes any active WebSocket connections belonging to that `deviceId`.
- **Short-lived one-time WS tickets**:
  - `issueWsTicket({ deviceId, isLocalAdmin, ttlMs = 30_000 })`: single-use token consumed on WS upgrade.
  - On loopback: `/ws?ticket=<ticket>` accepted.
  - On LAN (browser fallback): `POST /api/v1/ws-ticket` (Bearer auth) issues a 15s single-use ticket accepted via `Sec-WebSocket-Protocol: agyremote.v1, agyremote.ticket.<ticket>` (server echoes `Sec-WebSocket-Protocol: agyremote.v1`). Native iOS/Watch clients use `Authorization: Bearer <deviceToken>` header on WS upgrade.

### 2.3 Error Envelope
All HTTP errors return:
```json
{
  "error": {
    "code": "ERROR_CODE",
    "message": "Human-readable message",
    "details": {}
  }
}
```
Codes: `UNAUTHORIZED` (401), `FORBIDDEN_NETWORK` (403), `PAIR_CODE_INVALID` (400), `PAIR_CODE_EXPIRED` (400), `PAIR_CODE_LOCKED` (429), `INVALID_REQUEST` (400), `APPROVAL_NOT_FOUND` (404), `APPROVAL_ALREADY_RESOLVED` (409), `QUESTION_NOT_FOUND` (404), `QUESTION_ALREADY_ANSWERED` (409), `CONVERSATION_NOT_FOUND` (404), `AGENTAPI_UNAVAILABLE` (503).

### 2.4 Approval Engine & Rule System (`approvals.mjs`)
- **Mode**: `"remote"` | `"desk"` (default `"remote"`).
  - When `PUT /api/v1/mode` or `PUT /api/v1/local/mode` switches to `"desk"`, if `deferPending !== false`, immediately resolve all `pending` approvals as `deferred_to_mac` (returning `{"decision": "ask", "reason": "Switched to Desk Mode"}` to waiting hooks and broadcasting `approval.resolved`).
- **Rule Configuration** (`rules.json`, persisted atomically):
  ```json
  {
    "autoAllowReadOnly": true,
    "readOnlyTools": [
      "read_file", "view_file", "list_dir", "find_by_name", "grep_search",
      "search_web", "update_focus", "update_steps", "list_resources", "read_resource"
    ],
    "allowCommandPatterns": [
      "^git\\s+(status|diff|log|branch|show)\\b",
      "^(ls|pwd|whoami|date|which)\\b"
    ],
    "denyCommandPatterns": [
      "rm\\s+-rf\\s+/($|\\s)",
      ":\\(\\)\\{\\s*:\\|:\\&\\s*\\};:"
    ],
    "highRiskPatterns": [
      "rm\\s+-rf",
      "git\\s+push\\s+.*--force",
      "\\bsudo\\b",
      "chmod\\s+-R\\s+777",
      "mkfs\\b",
      "dd\\s+if="
    ],
    "projectOverrides": {}
  }
  ```
  - When updating rules via `PUT /api/v1/rules` or `PUT /api/v1/local/rules`: validate every regex pattern with `new RegExp(p)` and enforce max pattern length (`256`) and max count (`100`), returning `400 INVALID_REQUEST` if invalid.
- **PreToolUse Evaluation Order**:
  1. Extract `toolCall.name` and command/target string from `toolCall.args` (`CommandLine`, `command`, `Path`, `path`, `TargetFile`, etc.). If `toolCall.name` is missing while in Desk Mode or offline, return `{ decision: "ask" }`.
  2. Check `denyCommandPatterns` (and per-project override deny patterns) -> if matched, immediately return `{ decision: "deny", reason: "Blocked by LAN Remote policy" }`.
  3. Check `respectHostTurboMode` against `~/.gemini/config/config.json` (`AGENT_PERMISSION_PRESET_TURBO` for all tools, or `CASCADE_COMMANDS_AUTO_EXECUTION_EAGER` for command tools) -> if active, immediately return `{ decision: "allow", reason: "Antigravity Turbo mode active" }` (evaluated BEFORE Desk/Offline checks because Antigravity `PreToolUse` treats `"ask"` as an explicit confirmation prompt that overrides Turbo mode).
  4. Check `autoAllowReadOnly && readOnlyTools.includes(toolName)` (including `update_focus`, `update_steps`, `read_file`, etc.) OR `allowCommandPatterns` (for command tools) -> immediately return `{ decision: "allow", reason: "Auto-allowed by LAN Remote rule" }` (also evaluated BEFORE Desk/Offline checks so harmless read-only/UI tools never trigger confirmation popups).
  5. If `mode === "desk"` OR `onlineClientCount === 0` (when `requireOnlineClient !== false`): immediately return `{ decision: "ask", reason: mode === "desk" ? "Desk mode active" : "No remote client online" }`.
  5. Otherwise enqueue an `ApprovalRequest` (`status: "pending"`, `expiresAt = now + approvalTimeoutMs` default `120_000` ms):
     - Classify `riskLevel`: `"high"` if matches `highRiskPatterns` or writes outside workspace; `"medium"` for commands/writes; `"low"` otherwise.
     - Compute `summary` (concise command/action) and `redactedPreview`: mask secrets matching `(TOKEN|API_KEY|SECRET|PASSWORD|PASSWD|PRIVATE_KEY|ACCESS_KEY)\s*=\s*\S+`, `Bearer\s+[A-Za-z0-9._-]+`, `sk-[A-Za-z0-9_-]{10,}`, `ghp_[A-Za-z0-9]{10,}`, `AIza[A-Za-z0-9_-]{10,}` with `[REDACTED]`, and truncate preview to 240 chars.
     - Broadcast WS `approval.requested`.
     - Wait until first valid decision (`allow` -> `approved`, `deny` -> `denied`, `ask` -> `deferred_to_mac`) OR soft timeout (`expired`, returns Hook `{ decision: "ask", reason: "Approval timed out; deferred to Mac" }`).
     - If `rememberRule === true` and `decision === "allow"` on a command/tool, add an escaped exact rule to `allowCommandPatterns` (or `readOnlyTools`) and persist `rules.json`.
     - Concurrency invariant: First valid resolution wins atomically; subsequent attempts return `409 APPROVAL_ALREADY_RESOLVED`.
     - Keep last 50 resolved approvals in memory for `GET /api/v1/approvals?status=recent`.

### 2.5 Conversations & Transcript Streaming (`conversations.mjs`)
- Read-only discovery of `~/.gemini/antigravity/brain/<conversationId>/.system_generated/logs/transcript.jsonl` (path overridable via `brainDir` option for tests).
- Also supports optional `ANTIGRAVITY_LS_ADDRESS` + `ANTIGRAVITY_CSRF_TOKEN` (`POST /product.v1.ConversationService/ListConversations` and `GetConversation`) when present, merging with hook-observed state and local transcript scan.
- Incremental byte-offset reader per `transcript.jsonl` (`fs.watch` + safe debounce/stat check): NEVER writes, truncates, or locks `transcript.jsonl`. Handles partial trailing lines cleanly until `\n` arrives.
- Maps raw JSONL lines flexibly into `TranscriptItem[]` (a single JSONL line MAY emit 0, 1, or multiple items!):
  - **Antigravity 2.0 native format** (`source` / `type` / `created_at` / `step_index` / `content` / `tool_calls`):
    1. `type === "USER_INPUT"` or `source === "USER_EXPLICIT"`:
       - Emit `role: "user"`, `kind: "text"`.
       - Clean text: if `<USER_REQUEST>...</USER_REQUEST>` is present, extract ONLY the trimmed inner text (dropping `<ADDITIONAL_METADATA>`, `<USER_SETTINGS_CHANGE>`, `<SYSTEM_MESSAGE>`, etc.). Never expose raw `<USER_REQUEST>` XML tags in transcript items, conversation `title`, or `lastMessagePreview`.
       - If the cleaned text is empty, emit nothing.
       - Also use the first clean user request (truncated to ~60 chars) as `title` if the conversation's title is still the raw UUID.
    2. `type === "SYSTEM_MESSAGE"` or `source === "SYSTEM"`:
       - Skip completely (return `[]`) — internal system/background notifications must not clutter the mobile chat stream.
    3. `type === "GENERIC"` (`source === "MODEL"` raw tool-execution stdout/file dumps):
       - Skip completely (return `[]`) so giant file contents, diffs, and `Created At: ... Completed At: ...` dumps NEVER appear in the mobile chat!
    4. `type === "PLANNER_RESPONSE"` (`source === "MODEL"`):
       - Ignore `thinking` (internal chain-of-thought is never pushed as chat bubbles).
       - If `tool_calls` is a non-empty array: for each tool call `{ name, args }`, unwrap any JSON-stringified arg values (Antigravity stores e.g. `{"Path": "\"/abs/file.swift\""}`), skip pure UI-status housekeeping tools (`update_focus`, `update_steps`), and emit a **concise single-line** `role: "tool", kind: "tool_call"` item (`toolName: name`, `id: evt_<offset>_tc_<idx>`) whose `text` matches desktop-style concise activity labels (NO raw code snippets, NO `Content`/`Target`/`Replacement` dumps!):
         - `read_file` / `view_file` / `fast_read_slices` / `fast_quick_outline`: `已分析 <basename>` (or `已分析 <f1>, <f2>` for multi-file)
         - `edit_file` / `fast_apply_edits`: `已修改 <basename>` (or `已修改 <f1>, <f2>`)
         - `write_file`: `已写入 <basename>`
         - `run_command` / `fast_run_checks`: `执行命令: <toolSummary or first 60 chars of CommandLine>`
         - `search_web` / `grep_search` / `find_by_name` / `fast_batch_search`: `已搜索: <toolSummary or query/pattern>`
         - `call_mcp_tool`: `调用工具: <ToolName>`
         - Other tools: `执行操作: <name>`
         - Always apply `redact(...)` and cap single-line tool activity summary at 140 chars.
       - If `content` (assistant's visible reply text) is non-empty after trimming: emit `role: "assistant", kind: "text"` (`id: evt_<offset>_msg`).
  - **Generic / legacy JSONL format** (used by existing unit tests: `{ role: "user"|"assistant"|"tool"|"system", kind, text/content, toolCall, toolResult, error, timestamp }`):
    - Keep full backwards compatibility with existing `conversations.test.mjs` fixtures, while STILL stripping `<USER_REQUEST>...</USER_REQUEST>` tags if present in user text and NEVER emitting raw code dumps for tool_call/tool_result summaries when args contain `Content`/`Replacement`.
- `lastMessagePreview` on `ConversationSummary`: prefer the latest clean `user` or `assistant` text item (fall back to latest tool activity summary only if no text items exist), stripped of `<USER_REQUEST>` tags and redacted.
- On `/internal/hooks/stop`: call `this.conversations.scan()` synchronously BEFORE computing `summary` so the freshly written assistant reply in `transcript.jsonl` is included in `task.stopped` and Bark push!

### 2.6b Bark Offline Push Notifications (`notifications.mjs`)
- Persisted atomically to `notifications.json` (`mode: 0o600`) inside `dataDir`.
- Schema:
  ```json
  {
    "bark": {
      "enabled": false,
      "serverUrl": "https://api.day.app",
      "deviceKey": "",
      "group": "Antigravity",
      "sound": "",
      "notifyOnApproval": true,
      "notifyOnTaskStopped": true,
      "notifyOnQuestion": true,
      "notifyOnError": true
    }
  }
  ```
- Normalization & validation on `PUT /api/v1/notifications` and `PUT /api/v1/local/notifications`:
  - Accept either separate `{ serverUrl, deviceKey }` OR full Bark URL pasted into `serverUrl` or `deviceKey` (e.g. `https://api.day.app/MyKey/` -> splits to `serverUrl: "https://api.day.app"`, `deviceKey: "MyKey"`).
  - `serverUrl` MUST be `https:` or `http:` with a non-empty hostname; reject other schemes (`file:`, `javascript:`, etc.) or invalid URLs with `400 INVALID_REQUEST`.
  - If `bark.enabled === true` and `deviceKey` is empty -> return `400 INVALID_REQUEST`.
  - Sanitize `deviceKey` (no spaces/newlines/control chars; max 256 chars) and `group`/`sound` (max 64 chars).
- Delivery (`sendPush({ title, body, level })`):
  - Uses injectable `fetchImpl` (defaults to `globalThis.fetch`) with 5s timeout (`AbortSignal.timeout(5000)`).
  - POSTs JSON to `${serverUrl.replace(/\/+$/, '')}/${encodeURIComponent(deviceKey)}` with headers `{ 'content-type': 'application/json; charset=utf-8' }` and payload `{ title: redact(title).slice(0, 120), body: redact(body).slice(0, 240), group: config.group || 'Antigravity', ...(config.sound ? { sound: config.sound } : {}), level }`.
  - **Triggers** (fire-and-forget; never blocks hooks or throws unhandled rejections):
    - `approval.requested` (when `bark.enabled && bark.notifyOnApproval`): `level: "timeSensitive"`, title `"[<RISK>] 待审批 · <toolName>"`, body `<redactedPreview>`.
    - `task.stopped` (when `bark.enabled && (payload.error ? bark.notifyOnError : bark.notifyOnTaskStopped)`): `level: payload.error ? "timeSensitive" : "active"`, title `payload.error ? "任务异常中断 · <title>" : "任务已完成 · <title>"`, body `<error or summary>`.
    - `question.requested` (when `bark.enabled && bark.notifyOnQuestion`): `level: "timeSensitive"`, title `"Agent 需要确认"`, body `<question>`.
  - **Test endpoint** (`POST /api/v1/notifications/test` and `POST /api/v1/local/notifications/test`):
    - Synchronously awaits a test Bark push (`title: "Antigravity LAN Remote"`, `body: "Bark 离线推送测试成功（来自 <hostName>）"`, `level: "active"`), returning `200 { ok: true }` on HTTP 2xx (and Bark JSON `code === 200` if present), or `200 { ok: false, error: "<reason>" }` on failure (or `400 INVALID_REQUEST` if `deviceKey` is not configured).
  - **Also include `notifications`** in `GET /api/v1/local/overview` response!
- Tracks hook-reported `runState` (`running`, `waiting_approval`, `idle`) and `pendingApprovalCount`, emitting `conversation.updated` and `transcript.delta` (only to WS clients subscribed to `conversationId`).
- `sendMessage(conversationId, text)` -> spawns `agentapi send-message <conversationId> <text>` (exec injectable for tests; if `agentapi` missing or exits non-zero, throw `503 AGENTAPI_UNAVAILABLE` with stderr details).
- `createConversation(prompt, title)` -> spawns `agentapi new-conversation <prompt>` (checks exit code & stderr; returns `503 AGENTAPI_UNAVAILABLE` with clear guidance about `projectId` if unavailable/misconfigured).

### 2.6 Remote Questions (`questions.mjs` — Phase 4 MCP)
- `POST /internal/mcp/question`: accepts `{ conversationId?, question, options, allowFreeText?, timeoutSec? }`.
- If `mode === "desk"` or no online remote client -> immediately returns `{ status: "deferred_to_mac", selectedOption: null, freeText: "" }`.
- Otherwise creates `QuestionRequest` `{ id: "qst_...", conversationId, question, options, allowFreeText, status: "pending", createdAt, expiresAt }`, broadcasts WS `question.requested`, waits until answered via `POST /api/v1/questions/:id/answer` (or `/api/v1/local/questions/:id/answer` or WS `question.answer`) or timeout (`status: "timeout"`).
- Broadcasts `question.answered` on resolution. Duplicate answer returns `409 QUESTION_ALREADY_ANSWERED`.

### 2.7 HTTP REST Endpoints (Complete Surface)
Public (private-network checked):
- `GET /api/v1/health` -> `{ bridgeId, hostName, protocolVersion: 1, remoteMode, pairingActive, tlsEnabled, tlsFingerprint }`
- `POST /api/v1/pair` -> `{ deviceId, deviceToken, bridgeId, hostName }`

Bearer-authenticated (`/api/v1/*`):
- `POST /api/v1/ws-ticket` -> `{ ticket, expiresAt }`
- `GET /api/v1/devices` -> `{ devices: [...] }`
- `DELETE /api/v1/devices/:deviceId` -> `{ revoked: true, deviceId }`
- `GET /api/v1/status` -> `{ mode, hostName, bridgeId, onlineDeviceCount, pendingApprovalCount, activeConversationCount }`
- `PUT /api/v1/mode` -> `{ mode, deferredCount }`
- `GET /api/v1/approvals?status=pending|recent|all` -> `{ approvals: [...] }`
- `POST /api/v1/approvals/:id/decision` -> `{ approval }`
- `GET /api/v1/rules` -> rules JSON
- `PUT /api/v1/rules` -> updated rules JSON
- `GET /api/v1/notifications` -> notification settings JSON (`{ bark: {...} }`)
- `PUT /api/v1/notifications` -> updated notification settings JSON
- `POST /api/v1/notifications/test` -> `{ ok: boolean, error?: string }`
- `GET /api/v1/conversations?limit=20` -> `{ conversations: [...] }`
- `GET /api/v1/conversations/:id/transcript?afterEventId=&limit=50` -> `{ conversationId, items: [...] }`
- `POST /api/v1/conversations/:id/messages` -> `{ ok: true, conversationId }`
- `POST /api/v1/conversations` -> `{ ok: true, conversationId?, output? }`
- `POST /api/v1/questions/:id/answer` -> `{ question }`

Loopback-only Local Admin (`/api/v1/local/*`, used by `src/ui/app.js`):
- `GET /api/v1/local/overview`
- `POST /api/v1/local/pairing/start`
- `POST /api/v1/local/pairing/cancel`
- `PUT /api/v1/local/mode`
- `DELETE /api/v1/local/devices/:deviceId`
- `POST /api/v1/local/approvals/:id/decision`
- `POST /api/v1/local/questions/:id/answer`
- `PUT /api/v1/local/rules`
- `GET /api/v1/local/notifications`
- `PUT /api/v1/local/notifications`
- `POST /api/v1/local/notifications/test`
- `POST /api/v1/local/conversations`
- `POST /api/v1/local/ws-ticket`

Internal IPC (`127.0.0.1` + `X-Bridge-IPC-Secret`):
- `POST /internal/hooks/pre-tool-use` -> `200 { decision, reason? }`
- `POST /internal/hooks/post-tool-use` -> `204`
- `POST /internal/hooks/stop` -> `204`
- `POST /internal/mcp/question` -> `200 { status, selectedOption, freeText }`

### 2.8 WebSocket Protocol (`/ws`, `ws-server.mjs`)
- Zero-dependency RFC 6455 server: handles handshake (`258EAFA5-E914-47DA-95CA-C5AB0DC85B11`), `Sec-WebSocket-Protocol` negotiation (`agyremote.v1`), masked client frames (text, ping, pong, close, 16-bit and 64-bit payload lengths, fragmented continuation frames), server ping/pong, clean close.
- Envelope: `{ type, seq, timestamp, payload }` where `seq` is monotonically increasing integer.
- Server -> Client: `snapshot`, `approval.requested`, `approval.resolved`, `conversation.updated`, `transcript.delta`, `task.stopped`, `mode.changed`, `question.requested`, `question.answered`, `pong`.
- Client -> Server: `ping`, `subscribe`, `unsubscribe`, `approval.decide`, `question.answer`.

### 2.9 Hook Scripts & MCP Server
- `plugin/hooks/pre-tool-use.mjs`:
  - Reads stdin JSON, reads `runtime.json`, POSTs to `http://127.0.0.1:<ipcPort>/internal/hooks/pre-tool-use` with soft timeout `155_000` ms (overridable via `AGY_REMOTE_HOOK_TIMEOUT_MS`).
  - ANY error (missing `runtime.json`, ECONNREFUSED, invalid JSON, timeout) MUST output `{"decision":"ask","reason":"..."}` to stdout and exit `0` within < 200ms on connection failure.
- `plugin/hooks/post-tool-use.mjs` & `plugin/hooks/stop.mjs`:
  - Fire-and-forget POST with 2s timeout; swallow any errors, output `{}` to stdout, exit `0`.
- `plugin/mcp/server.mjs`:
  - Lightweight JSON-RPC 2.0 over stdio MCP server implementing `initialize`, `notifications/initialized`, `tools/list`, and `tools/call` for `ask_remote_user`.
  - Input schema: `{ question: string (required), options: string[] (required), allowFreeText?: boolean, timeoutSec?: number }`.
  - Calls Sidecar `POST /internal/mcp/question`; if Sidecar unreachable, returns structured result `{ status: "unavailable", message: "LAN Remote Bridge is not running; ask user in desktop chat." }` instead of crashing.

---

## 3. Part B Contract: Apple Shared Swift Package (`apple/Shared`)

Swift 6 (`swift-tools-version: 6.0`), platforms `.iOS(.v17)`, `.watchOS(.v10)`, `.macOS(.v14)` (macOS included so `swift test` runs natively on Mac!). Library product name: `AntigravityRemoteShared`.

### 3.1 Exact Public Data Models (`Codable`, `Sendable`, `Equatable`)
All JSON coding keys match `docs/PROTOCOL.md` camelCase + ISO-8601 UTC dates (supporting both fractional seconds and whole-second ISO-8601 strings on decode):
- `public enum RemoteMode: String, Codable, Sendable, Equatable, CaseIterable` (`.remote`, `.desk`)
- `public enum RiskLevel: String, Codable, Sendable, Equatable, CaseIterable` (`.low`, `.medium`, `.high`)
- `public enum ApprovalStatus: String, Codable, Sendable, Equatable` (`.pending`, `.approved`, `.denied`, `.deferredToMac = "deferred_to_mac"`, `.expired`)
- `public enum ApprovalDecision: String, Codable, Sendable, Equatable` (`.allow`, `.deny`, `.ask`)
- `public enum ConversationRunState: String, Codable, Sendable, Equatable` (`.idle`, `.running`, `.cancelling`, `.waitingApproval = "waiting_approval"`)
- `public enum TranscriptRole: String, Codable, Sendable, Equatable` (`.user`, `.assistant`, `.tool`, `.system`)
- `public enum TranscriptKind: String, Codable, Sendable, Equatable` (`.text`, `.toolCall = "tool_call"`, `.toolResult = "tool_result"`, `.error`, `.status`)
- `public enum JSONValue: Codable, Sendable, Equatable` (`.string(String)`, `.number(Double)`, `.bool(Bool)`, `.array([JSONValue])`, `.object([String: JSONValue])`, `.null`) with `public var prettyPrinted: String`.
- `public struct ApprovalRequest: Codable, Sendable, Equatable, Identifiable`:
  `id: String`, `conversationId: String`, `conversationTitle: String?`, `stepIdx: Int?`, `toolName: String`, `riskLevel: RiskLevel`, `summary: String`, `redactedPreview: String`, `cwd: String?`, `args: [String: JSONValue]`, `status: ApprovalStatus`, `createdAt: Date`, `expiresAt: Date`, `resolvedAt: Date?`, `resolvedBy: String?`, `decision: ApprovalDecision?`
- `public struct ApprovalResolvedPayload: Codable, Sendable, Equatable`:
  `id: String`, `status: ApprovalStatus`, `decision: ApprovalDecision?`, `resolvedBy: String?`, `resolvedAt: Date?`
- `public struct ConversationSummary: Codable, Sendable, Equatable, Identifiable`:
  `id: String`, `title: String`, `projectPath: String?`, `runState: ConversationRunState`, `pendingApprovalCount: Int`, `lastMessagePreview: String?`, `updatedAt: Date`
- `public struct TranscriptItem: Codable, Sendable, Equatable, Identifiable`:
  `id: String`, `conversationId: String`, `role: TranscriptRole`, `kind: TranscriptKind`, `text: String`, `toolName: String?`, `toolStatus: String?`, `timestamp: Date`
- `public struct RemoteQuestion: Codable, Sendable, Equatable, Identifiable`:
  `id: String`, `conversationId: String?`, `question: String`, `options: [String]`, `allowFreeText: Bool`, `status: String`, `createdAt: Date`, `expiresAt: Date`
- `public struct QuestionAnsweredPayload: Codable, Sendable, Equatable`:
  `id: String`, `status: String`, `selectedOption: String?`, `freeText: String?`
- `public struct TaskStoppedPayload: Codable, Sendable, Equatable`:
  `conversationId: String`, `title: String?`, `terminationReason: String?`, `error: String?`, `summary: String?`
- `public struct DeviceInfo: Codable, Sendable, Equatable, Identifiable`:
  `deviceId: String` (`public var id: String { deviceId }`), `deviceName: String`, `deviceType: String`, `online: Bool`, `createdAt: Date?`, `lastSeenAt: Date?`
- `public struct BridgeHealth: Codable, Sendable, Equatable`:
  `bridgeId: String`, `hostName: String`, `protocolVersion: Int`, `remoteMode: RemoteMode`, `pairingActive: Bool`, `tlsEnabled: Bool?`, `tlsFingerprint: String?`
- `public struct BridgeStatus: Codable, Sendable, Equatable`:
  `mode: RemoteMode`, `hostName: String`, `bridgeId: String`, `onlineDeviceCount: Int`, `pendingApprovalCount: Int`, `activeConversationCount: Int`
- `public struct ProjectRuleOverride: Codable, Sendable, Equatable`:
  `allowCommandPatterns: [String]?`, `denyCommandPatterns: [String]?`
- `public struct ApprovalRules: Codable, Sendable, Equatable`:
  `autoAllowReadOnly: Bool`, `readOnlyTools: [String]`, `allowCommandPatterns: [String]`, `denyCommandPatterns: [String]`, `highRiskPatterns: [String]`, `projectOverrides: [String: ProjectRuleOverride]`
- `public struct BarkNotificationConfig: Codable, Sendable, Equatable`:
  `enabled: Bool`, `serverUrl: String`, `deviceKey: String`, `group: String`, `sound: String`, `notifyOnApproval: Bool`, `notifyOnTaskStopped: Bool`, `notifyOnQuestion: Bool`, `notifyOnError: Bool`
- `public struct NotificationSettings: Codable, Sendable, Equatable`:
  `bark: BarkNotificationConfig`
- `public struct NotificationTestResult: Codable, Sendable, Equatable`:
  `ok: Bool`, `error: String?`
- `public struct PairingResponse: Codable, Sendable, Equatable`:
  `deviceId: String`, `deviceToken: String`, `bridgeId: String`, `hostName: String`
- `public struct BridgeErrorDetail: Codable, Sendable, Equatable`: `code: String`, `message: String`
- `public struct BridgeErrorEnvelope: Codable, Sendable, Equatable`: `error: BridgeErrorDetail`
- `public enum BridgeClientError: Error, LocalizedError, Sendable, Equatable`:
  `.unauthorized`, `.forbiddenNetwork`, `.approvalAlreadyResolved`, `.notFound(String)`, `.agentApiUnavailable(String)`, `.invalidRequest(String)`, `.pairError(code: String, message: String)`, `.network(String)`, `.invalidURL`, `.certificatePinMismatch`
- `public struct HostProfile: Codable, Sendable, Equatable, Identifiable, Hashable`:
  `id: String` (equals `bridgeId`), `hostName: String`, `lanHost: String`, `tailscaleHost: String?`, `port: Int`, `deviceId: String`, `deviceToken: String`, `useTLS: Bool`, `tlsFingerprint: String?`, `lastConnectedAt: Date?`
- `public struct PairingURI: Sendable, Equatable`:
  `host: String`, `port: Int`, `code: String`, `fingerprint: String`, `tlsFingerprint: String?`
  + `public static func parse(_ raw: String) -> PairingURI?`
- `public struct SnapshotPayload: Codable, Sendable, Equatable`:
  `mode: RemoteMode`, `hostName: String`, `pendingApprovals: [ApprovalRequest]`, `pendingQuestions: [RemoteQuestion]?`, `conversations: [ConversationSummary]`, `connectedDevices: [DeviceInfo]?`
- `public struct TranscriptDeltaPayload: Codable, Sendable, Equatable`:
  `conversationId: String`, `items: [TranscriptItem]`
- `public enum ServerEvent: Sendable, Equatable`:
  - `.snapshot(SnapshotPayload)`
  - `.approvalRequested(ApprovalRequest)`
  - `.approvalResolved(ApprovalResolvedPayload)`
  - `.conversationUpdated(ConversationSummary)`
  - `.transcriptDelta(TranscriptDeltaPayload)`
  - `.taskStopped(TaskStoppedPayload)`
  - `.modeChanged(RemoteMode)`
  - `.questionRequested(RemoteQuestion)`
  - `.questionAnswered(QuestionAnsweredPayload)`
  - `.pong(serverTime: Date?)`
  - `.unknown(type: String)`
  + `public static func decode(from data: Data) throws -> (seq: Int, timestamp: Date?, event: ServerEvent)`
- `public enum ClientCommand: Sendable, Equatable`:
  `.ping`, `.subscribe(conversationId: String)`, `.unsubscribe(conversationId: String)`, `.approvalDecide(id: String, decision: ApprovalDecision, reason: String?)`, `.questionAnswer(id: String, selectedOption: String?, freeText: String?)`
  + `public func encodeData() throws -> Data`
- `public enum WatchSyncPayload: Codable, Sendable, Equatable`:
  `.syncHostProfile(HostProfile)`, `.clearHostProfile(bridgeId: String?)`, `.relayApprovalDecision(approvalId: String, decision: ApprovalDecision, reason: String?)`, `.relaySendMessage(conversationId: String, text: String)`, `.relayQuestionAnswer(questionId: String, selectedOption: String?, freeText: String?)`
  + `public func toDictionary() throws -> [String: Any]` and `public static func fromDictionary(_ dict: [String: Any]) throws -> WatchSyncPayload`
- `public struct ComplicationSnapshot: Codable, Sendable, Equatable`:
  `hostName: String`, `mode: RemoteMode`, `pendingApprovalCount: Int`, `runningConversationCount: Int`, `topApprovalSummary: String?`, `updatedAt: Date`
  + `public final class AppGroupSnapshotStore: Sendable` with `public static let defaultSuiteName = "group.com.antigravity.lanremote"`, `public init(suiteName: String = defaultSuiteName)`, `public func save(_ snapshot: ComplicationSnapshot)`, `public func load() -> ComplicationSnapshot?`
- `public struct DiscoveredBridge: Identifiable, Sendable, Equatable, Hashable`:
  `id: String`, `name: String`, `host: String`, `port: Int`, `bridgeId: String?`, `protocolVersion: Int`
- `public enum ConnectionState: Sendable, Equatable`:
  `.disconnected`, `.connecting`, `.connected(endpoint: String)`, `.reconnecting(attempt: Int)`
- `public enum BridgeEventNotification: Sendable, Equatable`:
  `.connectionState(ConnectionState)`, `.event(ServerEvent)`

### 3.2 Exact Public Services & Stores
- `public protocol HTTPTransport: Sendable`:
  `func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)`
- `public protocol WebSocketTransport: Sendable`:
  `func connect(request: URLRequest) async throws`
  `func send(text: String) async throws`
  `func receive() async throws -> String`
  `func close() async`
- `public struct CertificatePinningValidator: Sendable`:
  `public static func sha256Hex(of derData: Data) -> String`
  `public static func matches(derData: Data, expectedFingerprint: String) -> Bool`
- `public actor LanBridgeClient`:
  - `public init(profile: HostProfile, platform: String = "ios", httpTransport: (any HTTPTransport)? = nil, wsTransportFactory: (@Sendable () -> any WebSocketTransport)? = nil, baseReconnectDelaySeconds: Double = 1.0, heartbeatIntervalSeconds: Double = 15.0)`
  - `public static func fetchHealth(host: String, port: Int, useTLS: Bool = false, tlsFingerprint: String? = nil, httpTransport: (any HTTPTransport)? = nil) async throws -> BridgeHealth`
  - `public static func pair(host: String, port: Int, useTLS: Bool = false, tlsFingerprint: String? = nil, pairCode: String, deviceName: String, deviceType: String, devicePublicId: String, httpTransport: (any HTTPTransport)? = nil) async throws -> PairingResponse`
  - `public func activeEndpointHost() -> String`
  - `public func fetchStatus() async throws -> BridgeStatus`
  - `public func setMode(_ mode: RemoteMode, deferPending: Bool = true) async throws -> RemoteMode`
  - `public func fetchApprovals(status: String = "pending") async throws -> [ApprovalRequest]`
  - `public func decideApproval(id: String, decision: ApprovalDecision, reason: String? = nil, rememberRule: Bool = false) async throws -> ApprovalRequest`
  - `public func fetchRules() async throws -> ApprovalRules`
  - `public func updateRules(_ rules: ApprovalRules) async throws -> ApprovalRules`
  - `public func fetchNotificationSettings() async throws -> NotificationSettings`
  - `public func updateNotificationSettings(_ settings: NotificationSettings) async throws -> NotificationSettings`
  - `public func sendTestNotification() async throws -> NotificationTestResult`
  - `public func fetchConversations(limit: Int = 20) async throws -> [ConversationSummary]`
  - `public func fetchTranscript(conversationId: String, afterEventId: String? = nil, limit: Int = 50) async throws -> [TranscriptItem]`
  - `public func sendMessage(conversationId: String, text: String) async throws`
  - `public func createConversation(prompt: String, title: String? = nil) async throws`
  - `public func answerQuestion(id: String, selectedOption: String?, freeText: String? = nil) async throws`
  - `public func fetchDevices() async throws -> [DeviceInfo]`
  - `public func revokeDevice(deviceId: String) async throws`
  - `public func connectEvents() -> AsyncStream<BridgeEventNotification>`
  - `public func subscribe(conversationId: String) async`
  - `public func unsubscribe(conversationId: String) async`
  - `public func disconnect() async`
  - **Multi-endpoint fallback**: tries `profile.lanHost` first; on network/transport error (not 401/403/409/400/404) when `profile.tailscaleHost` is non-empty, transparently retries against `profile.tailscaleHost` and updates `activeEndpointHost`.
- `public protocol SecureCredentialStore: Sendable`:
  `func loadProfiles() throws -> [HostProfile]`
  `func saveProfiles(_ profiles: [HostProfile]) throws`
  `func loadSelectedHostId() -> String?`
  `func saveSelectedHostId(_ id: String?)`
- `public final class KeychainCredentialStore: SecureCredentialStore` (Apple Security Keychain)
- `public final class InMemoryCredentialStore: SecureCredentialStore` (thread-safe in-memory store for unit tests)
- `@Observable @MainActor public final class ApprovalStore`:
  - Stored properties: `connectionState: ConnectionState`, `mode: RemoteMode`, `hostName: String`, `pendingApprovals: [ApprovalRequest]`, `recentApprovals: [ApprovalRequest]`, `pendingQuestions: [RemoteQuestion]`, `conversations: [ConversationSummary]`, `transcriptsByConversation: [String: [TranscriptItem]]`, `devices: [DeviceInfo]`, `rules: ApprovalRules?`, `notificationSettings: NotificationSettings?`, `inFlightApprovalIds: Set<String>`, `lastError: String?`, `activeProfile: HostProfile?`, `savedProfiles: [HostProfile]`
  - Callbacks: `onApprovalRequested: (@MainActor (ApprovalRequest) -> Void)?`, `onTaskStopped: (@MainActor (TaskStoppedPayload) -> Void)?`, `onQuestionRequested: (@MainActor (RemoteQuestion) -> Void)?`
  - `public init(credentialStore: any SecureCredentialStore = KeychainCredentialStore(), snapshotStore: AppGroupSnapshotStore? = nil, platform: String = "ios", clientFactory: (@Sendable (HostProfile, String) -> LanBridgeClient)? = nil)`
  - Methods: `loadSavedProfiles()`, `connect(profile: HostProfile)`, `disconnect()`, `addAndConnect(profile: HostProfile)`, `updateProfile(_ profile: HostProfile)`, `removeProfile(id: String)`, `refreshAll() async`, `decide(approvalId: String, decision: ApprovalDecision, reason: String? = nil, rememberRule: Bool = false) async -> Bool`, `switchMode(_ mode: RemoteMode) async`, `saveRules(_ rules: ApprovalRules) async -> Bool`, `refreshNotificationSettings() async`, `saveNotificationSettings(_ settings: NotificationSettings) async -> Bool`, `sendTestNotification() async -> NotificationTestResult`, `loadTranscript(conversationId: String) async`, `subscribeTranscript(conversationId: String) async`, `unsubscribeTranscript(conversationId: String) async`, `sendMessage(conversationId: String, text: String) async -> Bool`, `createConversation(prompt: String, title: String? = nil) async -> Bool`, `answerQuestion(id: String, selectedOption: String?, freeText: String? = nil) async -> Bool`, `revokeDevice(deviceId: String) async`, `apply(event: ServerEvent)`
  - Invariants: `decide` deduplicates concurrent calls via `inFlightApprovalIds`, silently treats `BridgeClientError.approvalAlreadyResolved` (409) as resolved without setting `lastError`, updates `ComplicationSnapshot` if `snapshotStore != nil`.
- `@Observable @MainActor public final class BonjourDiscovery`:
  - `public var discoveredBridges: [DiscoveredBridge]`
  - `public var isSearching: Bool`
  - `public init()`
  - `public func start()`
  - `public func stop()`

---

## 4. Verification Strategy

- **Part A (Node.js)**:
  - Codex runs `node --test ./plugin/sidecars/lan-bridge/test/*.test.mjs` directly (using the discovered Node 24 binary).
  - Tests MUST cover:
    1. Auth: pairing code expiry, 5-attempt lockout, single-use consumption, Bearer validation, device revocation closing active WS, private-network & IPv4-mapped IPv6 filtering.
    2. Approvals: rule engine (read-only auto-allow, allow patterns, deny patterns, invalid regex rejection, risk classification, secret redaction), concurrency (parallel decisions -> first wins, second gets `409`), soft timeout returning `ask`, Desk Mode deferring pending approvals, `rememberRule`.
    3. Conversations: read-only incremental `transcript.jsonl` tailing (partial line buffering + append detection), `agentapi` mock invocation & 503 handling.
    4. WebSocket RFC 6455: tested with real Node 24 built-in `WebSocket` client (`snapshot`, `ping`/`pong`, `subscribe`/`transcript.delta`, `approval.requested`, `approval.decide`, `approval.resolved`, `question.requested`/`question.answer`).
    5. Hook robustness: `pre-tool-use.mjs` with Sidecar stopped returns `{"decision":"ask"}` in < 200ms with exit code 0; `post-tool-use.mjs` and `stop.mjs` return `{}` with exit code 0.
    6. End-to-end flow: live Sidecar + WS client + real spawned `pre-tool-use.mjs` + `post-tool-use.mjs` + `stop.mjs` + `mcp/server.mjs` (`ask_remote_user`).
- **Part B (Swift)**:
  - Codex writes `apple/Shared` and comprehensive Swift Testing / XCTest suite; per `codex-collab` sandbox rules, Codex should NOT hang on SwiftPM/loopback inside Seatbelt — Antigravity executes `cd apple/Shared && swift test` from the host and feeds back any failures via `codex_resume`.
  - Antigravity also validates SwiftUI compilation for `iOSApp`, `WatchApp`, and `WatchComplications` against the installed Xcode SDKs.
