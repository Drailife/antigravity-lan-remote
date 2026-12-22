# 通信协议规范（PROTOCOL.md）

本文档定义 Mac 上的共享桥接服务（`lan-bridge`）与 iOS / watchOS 客户端之间的 **HTTP REST API** 与 **WebSocket 实时协议**（Protocol Version `1`）。所有字段均使用 **camelCase**，时间戳统一使用 **ISO 8601 UTC 字符串**（如 `2026-12-08T07:10:00.000Z`）。

---

## 1. 基础约定

- **Base URL**：`http://<mac-lan-ip>:<port>`（默认端口 `18765`）
- **WebSocket URL**：`ws://<mac-lan-ip>:<port>/ws`
- **鉴权 Header**（除 `/api/v1/health` 与 `/api/v1/pair` 外必须携带）：
  ```http
  Authorization: Bearer <deviceToken>
  X-Client-Platform: ios | watchos | web
  X-Protocol-Version: 1
  ```
- 支持 DeepSeek Harness 与 Claude Code 会话的客户端在 HTTP 请求和 WebSocket 握手中发送 `X-Client-Capabilities: deepseek,claude`。服务端按逗号拆分能力标记，忽略大小写和标记两侧的空白。
- 缺少 `claude` 标记时，`GET /api/v1/conversations` 和 WebSocket `snapshot` 的会话列表会过滤 Claude Code 会话，WebSocket 也会过滤其 `conversation.updated`、`conversation.deleted`、`transcript.delta` 和 `task.stopped` 事件。`deepseek` 标记同样控制对应的 DeepSeek Harness 会话和事件。本地管理端视为支持两种能力。
- **统一错误响应格式**：
  ```json
  {
    "error": {
      "code": "APPROVAL_ALREADY_RESOLVED",
      "message": "This approval request was already decided by another device.",
      "details": {}
    }
  }
  ```

常见错误码：
- `UNAUTHORIZED` (401)：Token 无效或已撤销
- `FORBIDDEN_NETWORK` (403)：来源 IP 不在允许的私网网段
- `PAIR_CODE_INVALID` / `PAIR_CODE_EXPIRED` / `PAIR_CODE_LOCKED` (400/429)
- `APPROVAL_NOT_FOUND` (404) / `APPROVAL_ALREADY_RESOLVED` (409)
- `CONVERSATION_NOT_FOUND` (404)
- `AGENTAPI_UNAVAILABLE` (503)：Sidecar 无法调用 `agentapi` 或未配置 `projectId`

---

## 2. 核心数据模型

### 2.1 `ApprovalRequest`

```json
{
  "id": "apr_01J...",
  "conversationId": "14baeb07-f7f5-485a-a096-5726874f9d96",
  "conversationTitle": "Fix remote control proxy",
  "stepIdx": 19,
  "toolName": "run_command",
  "riskLevel": "medium",
  "summary": "./gradlew assembleDebug",
  "redactedPreview": "./gradlew assembleDebug",
  "cwd": "/Users/troyng/Project/XbotGo-Android",
  "args": {
    "CommandLine": "./gradlew assembleDebug"
  },
  "status": "pending",
  "createdAt": "2026-12-08T07:10:00.000Z",
  "expiresAt": "2026-12-08T07:12:00.000Z",
  "resolvedAt": null,
  "resolvedBy": null,
  "decision": null
}
```

- `riskLevel`：`"low"` | `"medium"` | `"high"`（Sidecar 基于启发式规则标注，如包含 `rm -rf`、`git push --force`、`sudo`、跨目录写文件为 `"high"`）
- `status`：`"pending"` | `"approved"` | `"denied"` | `"deferred_to_mac"` | `"expired"`

### 2.2 审批状态机

```mermaid
stateDiagram-v2
  [*] --> pending: PreToolUse 命中需审批规则
  pending --> approved: 任意设备提交 allow
  pending --> denied: 任意设备提交 deny
  pending --> deferred_to_mac: 设备提交 ask 或切回在桌模式
  pending --> expired: 达到 expiresAt 软超时 (自动回退 Hook -> ask)
  approved --> [*]
  denied --> [*]
  deferred_to_mac --> [*]
  expired --> [*]
```

> **幂等与并发规则**：当 iPhone 与 Apple Watch 同时收到同一条审批并几乎同时点击时，Sidecar 仅接受**第一笔有效决策**，立刻向所有客户端广播 `approval.resolved`，第二笔请求返回 `409 APPROVAL_ALREADY_RESOLVED`（客户端静默刷新状态即可，不报崩溃错误）。

### 2.3 `ConversationSummary`

```json
{
  "id": "14baeb07-f7f5-485a-a096-5726874f9d96",
  "title": "Fix remote control proxy",
  "projectPath": "/Users/troyng/Project/XbotGo-Android",
  "runState": "running",
  "pendingApprovalCount": 1,
  "lastMessagePreview": "Running gradle build...",
  "updatedAt": "2026-12-08T07:10:05.000Z"
}
```

- `runState`：`"idle"` | `"running"` | `"cancelling"` | `"waiting_approval"`
- `provider` 可为 `"antigravity"`、`"codex"`、`"deepseek"` 或 `"claude"`。旧版记录省略此字段时，客户端按 Antigravity 处理。
- Claude Code 会话使用 `provider: "claude"`，`id` 格式为 `claude:<sessionUuid>`。审批、消息和会话事件通过 `conversationId` 引用同一个 ID。

### 2.4 `TranscriptItem`

```json
{
  "id": "evt_104",
  "conversationId": "14baeb07-f7f5-485a-a096-5726874f9d96",
  "role": "assistant",
  "kind": "text",
  "text": "构建已完成，所有 42 个单元测试通过。",
  "toolName": null,
  "toolStatus": null,
  "timestamp": "2026-12-08T07:10:12.000Z"
}
```

- `role`：`"user"` | `"assistant"` | `"tool"` | `"system"`
- `kind`：`"text"` | `"tool_call"` | `"tool_result"` | `"error"` | `"status"`

---

## 3. HTTP REST API 清单

### 3.1 健康检查与配对

| 方法与路径 | 鉴权 | 说明 |
| :--- | :--- | :--- |
| `GET /api/v1/health` | 无 | 返回 `bridgeId`、`hostName`、`protocolVersion`、`remoteMode`（`remote` \| `desk`）、`pairingActive` |
| `POST /api/v1/pair` | 配对码 | 请求体：`{ "pairCode": "123456", "deviceName": "Troy's iPhone", "deviceType": "ios", "devicePublicId": "<uuid>" }`；返回：`{ "deviceId": "...", "deviceToken": "...", "bridgeId": "...", "hostName": "..." }` |
| `GET /api/v1/devices` | Bearer | 列出已配对设备（含在线状态、最后活跃时间） |
| `DELETE /api/v1/devices/:deviceId` | Bearer | 撤销指定设备 Token |

### 3.2 模式与审批

| 方法与路径 | 鉴权 | 说明 |
| :--- | :--- | :--- |
| `GET /api/v1/status` | Bearer | 返回当前模式（`remote` \| `desk`）、在线设备数、待审批数量、活跃会话数及布尔值 `claudeAvailable` |
| `GET /api/v1/local/overview` | 仅本机管理端 | 返回桥接概况、会话快照及布尔值 `claudeAvailable` |
| `PUT /api/v1/mode` | Bearer | 切换模式：`{ "mode": "remote" \| "desk" }`。切到 `desk` 时，所有待审批可选择自动 `deferred_to_mac` |
| `GET /api/v1/approvals?status=pending` | Bearer | 拉取审批列表（支持 `pending` / `recent`） |
| `POST /api/v1/approvals/:id/decision` | Bearer | 提交审批决定：`{ "decision": "allow" \| "deny" \| "ask", "reason": "optional", "rememberRule": false }` |
| `GET /api/v1/rules` | Bearer | 获取自动放行 / 审批 / 拒绝过滤规则配置 |
| `PUT /api/v1/rules` | Bearer | 更新过滤规则配置 |
| `GET /api/v1/notifications` | Bearer | 获取离线推送配置（Bark 服务器地址、Device Key、分组与事件开关） |
| `PUT /api/v1/notifications` | Bearer | 更新离线推送配置 |
| `POST /api/v1/notifications/test` | Bearer | 立即触发一条 Bark 测试推送并返回 `{ "ok": true \| false, "error"?: "..." }` |

`claudeAvailable` 表示桥接服务是否找到 `claude` CLI。状态接口返回该字段时无需能力标记，旧版桥接服务可能省略该字段。

### 3.3 会话管理与发消息

| 方法与路径 | 鉴权 | 说明 |
| :--- | :--- | :--- |
| `GET /api/v1/conversations?limit=20` | Bearer | 列出最近会话（按 `updatedAt` 倒序） |
| `GET /api/v1/conversations/:id/transcript?afterEventId=&limit=50` | Bearer | 拉取会话增量/历史精简记录 |
| `POST /api/v1/conversations/:id/messages` | Bearer | 向已有会话追加消息，请求体包含 `text`。Claude Code 会话按 ID 恢复执行。 |
| `POST /api/v1/conversations` | Bearer | 创建新会话并开始执行。请求体包含 `prompt`，可选 `title` 和 `provider`，默认创建 Antigravity 会话。 |
| `GET /api/v1/models` | Bearer | 按 provider 返回模型列表。`claude` 是由 `{ id, label }` 对象组成的数组，当前模型 ID 为 `opus`、`sonnet` 和 `haiku`。无需能力标记。 |

创建 Claude Code 会话时指定 `provider: "claude"`，可选 `cwd`、`model` 和 `permissionMode`。

```json
{
  "prompt": "检查 git status",
  "provider": "claude",
  "model": "sonnet",
  "permissionMode": "plan"
}
```

`permissionMode` 允许 `default | acceptEdits | plan | dontAsk`，省略时默认为 `acceptEdits`。无效模式返回 `400`，缺少 Claude Code CLI 时返回 `503 CLAUDE_UNAVAILABLE`。创建成功后返回 `ok: true`、`provider: "claude"` 和形如 `claude:<sessionUuid>` 的 `conversationId`。

### 3.4 远程问答（Phase 4 MCP 联动）

| 方法与路径 | 鉴权 | 说明 |
| :--- | :--- | :--- |
| `POST /api/v1/questions/:id/answer` | Bearer | 提交多选/文本回答：`{ "selectedOption": "Option A", "freeText": "" }` |

---

## 4. WebSocket 实时协议（`/ws`）

连接建立时通过 HTTP Header 携带 `Authorization: Bearer <deviceToken>`（浏览器调试页如无法自定义 Header，仅允许在 `127.0.0.1` 上回退读取短期一次性 query ticket）。

### 4.1 通用消息信封

```json
{
  "type": "approval.requested",
  "seq": 42,
  "timestamp": "2026-12-08T07:10:00.000Z",
  "payload": {}
}
```

### 4.2 Server → Client 事件

| `type` | 触发时机 | `payload` 要点 |
| :--- | :--- | :--- |
| `snapshot` | 连接成功瞬间发送 | `{ mode, hostName, pendingApprovals: [...], conversations: [...], connectedDevices: [...] }` |
| `approval.requested` | 新工具调用需审批 | `ApprovalRequest` 完整对象（客户端立即触发通知与手表震动） |
| `approval.resolved` | 审批被任一设备处理或超时 | `{ id, status, decision, resolvedBy, resolvedAt }` |
| `conversation.updated` | 会话状态或摘要变化 | `ConversationSummary` |
| `transcript.delta` | 仅推给已订阅该会话的客户端 | `{ conversationId, items: [TranscriptItem, ...] }` |
| `task.stopped` | `Stop` Hook 触发 | `{ conversationId, title, terminationReason, error, summary }` |
| `mode.changed` | 模式切换 | `{ mode: "remote" \| "desk" }` |
| `question.requested` | Phase 4 MCP 远程提问 | `{ id, conversationId, question, options, allowFreeText, expiresAt }` |
| `pong` | 心跳响应 | `{ serverTime }` |

### 4.3 Client → Server 事件

| `type` | 说明 | `payload` |
| :--- | :--- | :--- |
| `ping` | 心跳（每 15s） | `{}` |
| `subscribe` | 订阅某个会话的 `transcript.delta` | `{ conversationId }` |
| `unsubscribe` | 取消订阅 | `{ conversationId }` |
| `approval.decide` | 通过 WS 快速提交审批（与 REST 等价） | `{ id, decision: "allow" \| "deny" \| "ask", reason? }` |
| `question.answer` | Phase 4 提交问答 | `{ id, selectedOption?, freeText? }` |

---

## 5. 内部 IPC 协议（仅 `127.0.0.1`，供 Hook / MCP 调用）

内部请求发往 `http://127.0.0.1:<ipcPort>`，并携带 `X-Bridge-IPC-Secret: <ipcSecret>`。`ipcPort` 和 `ipcSecret` 从 `runtime.json` 读取。

- `POST /internal/ping` 接收空 JSON 对象 `{}`，存活时返回 `200` 及包含 `ok: true`、`pid`、`bridgeId`、`lanPort`、`webUiPort`、`remoteProxyPort`、`tlsEnabled` 和 `startedAt` 的 JSON。插件用它探测并复用共享的单实例 `lan-bridge`。
- `POST /internal/hooks/pre-tool-use` 接收 `provider`、`conversationId`、`cwd`、`workspacePaths` 和 `toolCall: { name, args }`，同步等待规则命中、客户端决策或软超时。宿主提供非空字符串时，可选字段 `permissionMode`（如 `acceptEdits`、`bypassPermissions`）和 `approvalPolicy`（如 `never`、`on-request`）用于传递原生权限设置。返回 HTTP `200` 及 `{"decision": "allow"|"deny"|"ask"|"passthrough", "reason": "..."}`。
- `POST /internal/hooks/post-tool-use` 接收 `provider`、`conversationId`、`cwd`、`toolCall: { name, args }` 和可选的 `error`，返回 `204 No Content`。
- `POST /internal/hooks/stop` 接收 `provider`、`conversationId`、`cwd`、`terminationReason`、`fullyIdle` 及可选的 `summary` 和 `error`，返回 `204 No Content`。
- `POST /internal/mcp/question`（Phase 4）：挂起等待手机/手表回答选择题并返回答案 JSON。

原生 Hook 的 `provider` 为 `"claude"` 或 `"codex"` 时，`conversationId` 分别使用 `claude:<session_id>` 或 `codex:<session_id>`。Antigravity Hook 可发送 `provider: "antigravity"` 或省略该字段，这两种写法都适用 `respectHostTurboMode`。

`allow` 表示明确批准，`deny` 表示明确拒绝。`passthrough` 表示交由宿主原生权限系统处理。Claude Code 和 Codex 在适用宿主绕过权限规则、Desk 模式、客户端离线、审批超时或中止、或切换到 Desk 模式释放待审批请求时，可收到 `passthrough`，其 Hook 输出 `{}`。Antigravity Hook 收到 `passthrough` 时会按 `ask` 处理，超时也回退为 `ask`。

`ask` 表示请求交回 Mac 确认，用于远程客户端明确选择在 Mac 上处理，或 Antigravity 需要桌面确认时。Claude Code 将其转为原生 Hook 的 `permissionDecision: "ask"`。Codex 将 `ask` 及 IPC 失败回退为 `{}`，只用 `hookSpecificOutput` 表达 `allow` 和 `deny`。Codex 插件当前注册 `SessionStart`、`PostToolUse` 和 `Stop`。
