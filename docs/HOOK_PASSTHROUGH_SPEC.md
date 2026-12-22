# Hook Passthrough & Host Permission Respect Specification

## 1. Problem Statement

Three hook permission defects were identified across Claude Code, Antigravity, and Codex:

1. **Claude Code (`A hook requires confirmation for <tool>` even in `bypassPermissions` mode)**:
   - `plugin/hooks/claude-hook.mjs` dropped `rawInput.permission_mode` (e.g. `bypassPermissions`, `acceptEdits`, `dontAsk`).
   - `approvals.mjs` returned `decision: "ask"` for Desk mode, offline mobile clients, timeouts, and non-read-only tools.
   - `claude-hook.mjs` and `plugins/claude-code/hooks/run-hook.sh` emitted `hookSpecificOutput.permissionDecision = "ask"` on `"ask"` AND on every fallback/error.
   - In Claude Code's official `PreToolUse` protocol, emitting `permissionDecision: "ask"` **forces a confirmation prompt (`A hook requires confirmation for ...`) even when `bypassPermissions` is active or the tool is in `permissions.allow`**.
   - Emitting `{}` (empty JSON object, exit 0) is Claude Code's official **pass-through / no-opinion** signal that cleanly defers to Claude Code's own permission system (auto-allowing in `bypassPermissions`, respecting `permissions.allow`/`deny`, and prompting natively in default mode when required).

2. **Antigravity (excessive hook confirmation prompts in Standard/Normal mode)**:
   - `plugin/hooks.json` used `"matcher": "*"` for `PreToolUse`, intercepting every tool call (including read-only/orchestration tools like `view_file_outline`, `invoke_subagent`, `manage_task`, `send_message`, `ask_question`, `mcp_agy-fast_fast_batch_search`, etc.).
   - Because Antigravity treats `PreToolUse` `decision: "ask"` as an explicit confirmation prompt, any tool outside the small `readOnlyTools` list triggered extra confirmation prompts in Desk mode / offline mode, including in-workspace edits (`edit_file`, `write_file`, `mcp_agy-fast_fast_apply_edits`) that Antigravity normally allows without prompting in Standard mode.

3. **Codex (latent `PreToolUse` defects)**:
   - `plugins/codex/hooks/hooks.json` currently does **not** register `PreToolUse` (only `SessionStart`, `PostToolUse`, `Stop`), so Codex does not currently exhibit the prompt storm.
   - However, `plugin/hooks/codex-hook.mjs` and `plugins/codex/hooks/run-hook.sh` contain latent `PreToolUse` code that emits unsupported `{ decision: "ask" }` instead of Codex's `hookSpecificOutput` (`allow`/`deny`) or `{}` pass-through, rejects `{}` as a failure in `run-hook.sh`, and drops `permission_mode` / `approval_policy`.

---

## 2. Shared IPC Contract (`POST /internal/hooks/pre-tool-use`)

### 2.1 Request Payload Fields (Additive, Backwards-Compatible)
```json
{
  "provider": "antigravity | claude | codex",
  "conversationId": "...",
  "cwd": "/path/to/repo",
  "workspacePaths": ["/path/to/repo"],
  "permissionMode": "default | plan | acceptEdits | dontAsk | bypassPermissions | auto",
  "approvalPolicy": "never | on-request | untrusted | ...",
  "toolCall": { "name": "...", "args": {} }
}
```
- `permissionMode` and `approvalPolicy` are optional strings; include only when present and non-empty in the host hook input.

### 2.2 Response Payload Contract
`POST /internal/hooks/pre-tool-use` returns HTTP `200` with:
```json
{
  "decision": "allow" | "deny" | "ask" | "passthrough",
  "reason": "Human-readable explanation"
}
```

#### Decision Semantics
| Decision | Meaning |
| :--- | :--- |
| `deny` | Explicit hard block (`denyCommandPatterns` match, or remote device clicked Deny). Enforced even in bypass/Turbo modes. |
| `allow` | Explicit approval (remote device clicked Approve, Antigravity Turbo/Eager, read-only/allowlist rule, or Antigravity safe in-workspace edit in Desk/offline mode). |
| `passthrough` | **LAN Remote has no opinion — transparently yield to host native permission system.** Used for non-Antigravity hosts (`claude`, `codex`) when: host bypass/auto mode applies, Desk mode is active, no remote client is online, approval times out, hook aborts, or `setMode('desk')` releases pending hooks. |
| `ask` | Explicit request to prompt on Mac: used when a user explicitly clicks "Defer to Mac" (`ask`) on a remote device, OR for Antigravity hooks that cannot use `{}` pass-through without bypassing native prompts (e.g. non-allowlisted shell commands or out-of-workspace writes in Desk/offline/timeout). |

---

## 3. Exact Module Specifications & Ownership

### Module A — `author_approvals`
**`owned_paths`**:
- `plugin/sidecars/lan-bridge/src/approvals.mjs`
- `plugin/sidecars/lan-bridge/test/decisions.test.mjs`
- `plugin/sidecars/lan-bridge/test/access.test.mjs`

**Requirements**:
1. **Expand `defaults.readOnlyTools`** (keep all existing entries) to cover Antigravity & Claude Code safe read-only/orchestration tools:
   - Antigravity additions: `view_file_outline`, `view_code_item`, `command_status`, `read_terminal`, `read_url_content`, `manage_task`, `manage_subagents`, `invoke_subagent`, `define_subagent`, `send_message`, `schedule`, `ask_question`, `search_marketplace`, `list_plugin_accounts`, `notify_user`, `task_boundary`, `mcp_agy-fast_fast_batch_search`, `mcp_agy-fast_fast_quick_outline`, `mcp_agy-fast_fast_read_slices`
   - Claude Code additions: `Agent`, `Task`, `TaskCreate`, `TaskUpdate`, `TaskOutput`, `TaskStop`, `TodoWrite`, `Skill`, `ToolSearch`, `AskUserQuestion`, `EnterPlanMode`, `ExitPlanMode`, `ListMcpResourcesTool`, `ReadMcpResourceTool`
2. **Multi-file edit path extraction (for `mcp_agy-fast_fast_apply_edits` / batch edit tools)**:
   - When `args.edits` is a non-empty array of objects containing string `.path`, validate every target path against `outside(editPath, hook.cwd, roots)`.
   - Extract `editPaths`:
     - If single `path` is non-empty, `targetPaths = [path]`.
     - Else if `Array.isArray(args.edits)` and every entry has a non-empty string `.path`, `targetPaths = args.edits.map(e => e.path)`.
     - Otherwise `targetPaths = []`.
   - `isWorkspaceEscape`: `writing && targetPaths.some((p) => outside(p, hook.cwd, roots))`
   - `isSafeInWorkspaceEdit`: `writing && !commandTool && !highRiskCommand && targetPaths.length > 0 && roots.length > 0 && targetPaths.every((p) => !outside(p, hook.cwd, roots))`
   - Recognize Claude/Antigravity edit tools in `writing`: `/write|edit|replace|patch|delete|create|notebookedit/i.test(toolName)` (note: `NotebookEdit`, `MultiEdit`, `Edit`, `Write`, `edit_file`, `write_file`, `write_to_file`, `replace_file_content`, `multi_replace_file_content`, `mcp_agy-fast_fast_apply_edits` all match).
   - Recognize `delete` tools (`delete_file` or `/delete/i.test(toolName)`) as NOT `isSafeInWorkspaceEdit` (deletes should still be reviewed in Desk/offline if invoked via hook, or require explicit `autoApproveSafe`). Let's be explicit: `const isDelete = /delete/i.test(toolName);` and `isSafeInWorkspaceEdit` requires `!isDelete`.
3. **Host Permission Mode Awareness & Evaluation Order** in `Approvals.request(hook, signal)`:
   - Define `const provider = typeof hook.provider === 'string' && hook.provider ? hook.provider : 'antigravity';`
   - Define `const supportsPassthrough = provider === 'claude' || provider === 'codex';`
   - Define `const fallbackDecision = supportsPassthrough ? 'passthrough' : 'ask';`
   - **Step 0 — Missing `toolCall.name`**:
     - If `this.mode === 'desk'` -> `{ decision: fallbackDecision, reason: 'Desk mode active' }`
     - If `this.requireOnlineClient && !this.online()` -> `{ decision: fallbackDecision, reason: 'No remote client online' }`
     - Otherwise `throw invalid('Missing toolCall.name')`.
   - **Step 1 — Hard Deny Blacklist (`denyCommandPatterns`)**: ALWAYS evaluated first! Matches -> `{ decision: 'deny', reason: 'Blocked by LAN Remote policy' }`.
   - **Step 2 — Respect Host Bypass / Turbo Mode** (when `override.respectHostTurboMode ?? this.rules.respectHostTurboMode` is `true`):
     - If `provider === 'antigravity'`:
       - Existing `hostTurboState()` logic (`turbo.allTools || (commandTool && turbo.commands)`) -> `{ decision: 'allow', reason: 'Antigravity Turbo mode active' }`.
     - If `provider === 'claude'`:
       - `const pm = typeof hook.permissionMode === 'string' ? hook.permissionMode : '';`
       - If `pm === 'bypassPermissions'` -> `{ decision: 'passthrough', reason: 'Claude Code bypassPermissions mode active' }`.
       - If `pm === 'dontAsk'` -> `{ decision: 'passthrough', reason: 'Claude Code dontAsk mode active' }`.
       - If `pm === 'acceptEdits' && isSafeInWorkspaceEdit` -> `{ decision: 'passthrough', reason: 'Claude Code acceptEdits mode active' }`.
     - If `provider === 'codex'`:
       - `const pm = typeof hook.permissionMode === 'string' ? hook.permissionMode : '';`
       - `const ap = typeof hook.approvalPolicy === 'string' ? hook.approvalPolicy : '';`
       - If `pm === 'bypassPermissions' || ap === 'never'` -> `{ decision: 'passthrough', reason: 'Codex approval bypass active' }`.
   - **Step 3 — Read-only tools & safe read-only command allowlist**:
     - If `readOnly || allowed`:
       - If `supportsPassthrough` -> `{ decision: 'passthrough', reason: 'Auto-passed by LAN Remote rule' }` (cleaner for Claude/Codex: respects host `permissions.deny` and never triggers hook prompts).
       - Else (Antigravity) -> `{ decision: 'allow', reason: 'Auto-allowed by LAN Remote rule' }`.
   - **Step 4 — `autoApproveSafe` (when enabled and `!high`)**:
     - Return `{ decision: 'allow', reason: 'Auto-approved non-high-risk action' }`.
   - **Step 5 — Desk Mode / No Online Remote Client**:
     - If `this.mode === 'desk'` or (`this.requireOnlineClient && !this.online()`):
       - Reason: `this.mode === 'desk' ? 'Desk mode active' : 'No remote client online'`.
       - If `supportsPassthrough` -> `{ decision: 'passthrough', reason }`.
       - If `provider === 'antigravity' && isSafeInWorkspaceEdit` -> `{ decision: 'allow', reason: 'Workspace edit allowed while ' + reason.toLowerCase() }`.
       - Else (Antigravity shell command, out-of-workspace write, delete, or high-risk action) -> `{ decision: 'ask', reason }`.
   - **Step 6 — Remote Pending Approval & Timeout / Abort / Mode Switch**:
     - Store `fallbackDecision` on the pending entry (`entry.fallbackDecision = fallbackDecision`).
     - `expire`: resolve with `entry.fallbackDecision` (`'passthrough'` for Claude/Codex, `'ask'` for Antigravity), status `'expired'`.
     - `abort`: resolve with `entry.fallbackDecision`, status `'deferred_to_mac'`.
     - `setMode('desk', true)`: resolve each pending entry with `entry.fallbackDecision` (`'passthrough'` for Claude/Codex, `'ask'` for Antigravity), `'Switched to Desk Mode'`, `'mac'`, `'deferred_to_mac'`.
     - Explicit user decision via `decide(id, { decision: 'ask' })`: keeps `decision: 'ask'` (explicit user intent to defer to Mac).
   - Ensure `decisions` Map in `approvals.mjs` still only accepts `'allow' | 'deny' | 'ask'` from external `decide()` API (mobile clients never send `'passthrough'`).
   - Update `decisions.test.mjs` and `access.test.mjs` to cover all new paths thoroughly while preserving existing Antigravity security invariants.

---

### Module B — `author_claude_agy`
**`owned_paths`**:
- `plugin/hooks.json`
- `plugin/hooks/pre-tool-use.mjs`
- `plugin/hooks/claude-hook.mjs`
- `plugins/claude-code/hooks/run-hook.sh`
- `plugin/sidecars/lan-bridge/test/claude-plugin.test.mjs`

**Requirements**:
1. **`plugin/hooks.json`**:
   - Narrow `PreToolUse` `matcher` from `"*"` to:
     `"run_command|execute_command|send_command_input|bash|shell|shell_command|terminal|write_file|edit_file|write_to_file|replace_file_content|multi_replace_file_content|delete_file|apply_patch|run_workflow|mcp_agy-fast_fast_apply_edits|mcp_agy-fast_fast_run_checks"`
   - Keep `PostToolUse` `"matcher": "*"` and `Stop` unchanged.
2. **`plugin/hooks/pre-tool-use.mjs`**:
   - Accept `reply?.decision` in `['ask', 'allow', 'deny', 'passthrough']`.
   - For Antigravity, if `reply.decision === 'passthrough'`, map defensively to `{ decision: 'ask', reason: reply.reason || 'Deferred to Antigravity' }` (Antigravity has no `{}` passthrough without allowing; never silently allow).
   - Preserve `{ decision: 'ask', reason: 'Bridge unavailable; deferred to Mac' }` on IPC errors for Antigravity (safe default since `matcher` only intercepts mutating/command tools now).
3. **`plugin/hooks/claude-hook.mjs`**:
   - In `normalizeClaudeHookInput(eventName, rawInput)`:
     - Extract `permission_mode` from `rawInput`. When `typeof rawInput.permission_mode === 'string' && rawInput.permission_mode.trim()`, include `permissionMode: rawInput.permission_mode.trim()` in `pre-tool-use` payload.
   - In `formatClaudePreToolOutput(bridgeReply)`:
     - If `bridgeReply?.decision === 'passthrough'`, return `{}` (official Claude Code pass-through).
     - If `bridgeReply?.decision` is in `['allow', 'deny', 'ask']` and `typeof bridgeReply.reason === 'string'`, return:
       ```json
       {
         "hookSpecificOutput": {
           "hookEventName": "PreToolUse",
           "permissionDecision": "<decision>",
           "permissionDecisionReason": "<reason>"
         }
       }
       ```
     - For ANY missing/invalid/unavailable reply (`undefined`, `null`, malformed, timeout, HTTP error, invalid stdin), return `{}` (official Claude Code pass-through so Claude Code falls back to its own permission system instead of showing `A hook requires confirmation` during `bypassPermissions` or bridge restarts).
4. **`plugins/claude-code/hooks/run-hook.sh`**:
   - Update `fallback()` so `pre-tool-use` prints `{}` (exit 0) instead of `permissionDecision: "ask"`.
   - Keep `mcp` failing with exit 1 and stderr message.
5. **`plugin/sidecars/lan-bridge/test/claude-plugin.test.mjs`**:
   - Update expectations for `passthrough` and fallback outputs (`{}`).
   - Add tests verifying `permission_mode` (`bypassPermissions`, `acceptEdits`, `dontAsk`) normalization and end-to-end integration with a real `startBridge` instance (testing that `bypassPermissions` -> `{}` even when mobile client is online, while `denyCommandPatterns` like `rm -rf /` still returns `permissionDecision: 'deny'`).

---

### Module C — `author_codex`
**`owned_paths`**:
- `plugin/hooks/codex-hook.mjs`
- `plugins/codex/hooks/run-hook.sh`
- `plugin/sidecars/lan-bridge/test/codex-plugin.test.mjs`
- `docs/PROTOCOL.md`

**Requirements**:
1. **Keep `plugins/codex/hooks/hooks.json` untouched** (read-only; must continue registering only `SessionStart`, `PostToolUse`, `Stop` — NO `PreToolUse`).
2. **`plugin/hooks/codex-hook.mjs`**:
   - In `normalizeCodexHookInput(eventName, rawInput)`:
     - For `pre-tool-use`, extract optional `permission_mode` / `permissionMode` -> `permissionMode` (if non-empty string) and optional `approval_policy` / `approvalPolicy` -> `approvalPolicy` (if non-empty string).
   - In `formatCodexPreToolOutput(bridgeReply)`:
     - Codex CLI uses `hookSpecificOutput` (`hookEventName: 'PreToolUse'`, `permissionDecision: 'allow' | 'deny'`, `permissionDecisionReason`) and does NOT support `ask`.
     - If `bridgeReply?.decision === 'allow' || bridgeReply?.decision === 'deny'`, return:
       ```json
       {
         "hookSpecificOutput": {
           "hookEventName": "PreToolUse",
           "permissionDecision": "<allow|deny>",
           "permissionDecisionReason": "<string reason or ''>"
         }
       }
       ```
     - For `'passthrough'`, `'ask'`, or any missing/invalid/unavailable reply, return `{}` (clean Codex pass-through; NEVER emit unsupported `ask`).
3. **`plugins/codex/hooks/run-hook.sh`**:
   - In `fallback()`, `pre-tool-use` prints `{}` (exit 0).
   - In the `pre-tool-use)` case, accept `{}` as valid output (remove `[ "$output" != '{}' ]` check so clean pass-through `{}` is printed as-is!).
4. **`plugin/sidecars/lan-bridge/test/codex-plugin.test.mjs`**:
   - Update `PreToolUse` formatting, fallback, launcher, and error tests to assert `{}` pass-through and `hookSpecificOutput` for `allow`/`deny`.
   - Add test covering `permission_mode` / `approval_policy` normalization.
5. **`docs/PROTOCOL.md`**:
   - Update `/internal/hooks/pre-tool-use` section to document `permissionMode`, `approvalPolicy`, and `decision: "passthrough"` semantics across Antigravity, Claude Code, and Codex.

---

## 4. Global Read-Only Paths
- `plugin/sidecars/lan-bridge/src/ui/**`
- `plugins/codex/hooks/hooks.json`
- `plugins/claude-code/hooks/hooks.json`
- `apple/**`

## 5. Verification Split
- Each author runs targeted Node tests inside their worktree:
  `./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/<their-test>.test.mjs`
- Host Coordinator runs full suite after merge:
  `./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs`
- Host Coordinator syncs `plugin/` to `/Users/Russell/agent-skills/plugins/antigravity-lan-remote/`, updates Codex cached plugin if needed, and restarts the live `lan-bridge` daemon.
