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
  "desktopProjectId": "example-project",
  "desktopProjectName": "Android 客户端",
  "runState": "running",
  "pendingApprovalCount": 1,
  "lastMessagePreview": "Running gradle build...",
  "updatedAt": "2026-12-08T07:10:05.000Z"
}
```

- `runState`：`"idle"` | `"running"` | `"cancelling"` | `"waiting_approval"`
- `provider` 可为 `"antigravity"`、`"codex"`、`"deepseek"` 或 `"claude"`。旧版记录省略此字段时，客户端按 Antigravity 处理。
- Claude Code 会话使用 `provider: "claude"`，`id` 格式为 `claude:<sessionUuid>`。审批、消息和会话事件通过 `conversationId` 引用同一个 ID。

`desktopProjectId` 和 `desktopProjectName` 是可选的桌面项目标识和名称。`projectPath` 仍用于工作目录和文件浏览。

- Antigravity 读取桌面中继的 `projectId` 或 ConversationService 的 `metadata.projectId`。项目名称优先取服务提供的名称，否则按 ID 从本机 `~/.gemini/config/projects/<id>.json` 读取 `name`。名称缺失时使用目录名或项目 ID 前缀，分组仍以 ID 为准。
- iPhone 用引擎和项目 ID 区分项目。空字符串 ID 表示明确无项目，统一归入「最近」。没有 ID 字段时沿用工作目录分组，连目录也没有时归入「其他会话」。
- 在分组模式下，已置顶会话单独展示，其后固定为「最近」「其他会话」，再按最新消息时间排列项目。空分组不显示。平台筛选和搜索先于分组执行，切换为时间模式不影响分组偏好。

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
| `GET /api/v1/conversations/:id/transcript?afterEventId=&limit=50` | Bearer | 拉取会话增量/历史精简记录。可用 beforeEventId 替代 afterEventId，按时间正序返回指定消息之前最近的 limit 条，两者互斥且不包含游标消息 |
| `POST /api/v1/conversations/:id/messages` | Bearer | 向已有会话追加消息，请求体包含 `text`。Claude Code 会话按 ID 恢复执行。 |
| `POST /api/v1/conversations` | Bearer | 创建新会话并开始执行。请求体包含 `prompt` 和/或 `images`（最多 6 张已通过 `POST /api/v1/media/upload` 上传的本地图片路径），可选 `title` 和 `provider`，默认创建 Antigravity 会话。 |
| `GET /api/v1/models` | Bearer | 按 provider 返回模型列表。Antigravity 读取本机 `agy models`，失败时复用最近成功的列表，无缓存时返回空数组。iOS 新建和追问均传所选 `model` ID，未选或失效时提示选择。`claude` 是由 `{ id, label }` 对象组成的数组，当前模型 ID 为 `opus`、`sonnet` 和 `haiku`。无需能力标记。 |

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

### Codex 模型与项目分组

模型列表从本机 models_cache.json 读取可见项，缺失时沿用静态列表。客户端原样回传模型 ID。组合 ID 为 `cx:<模型>:<强度>[:fast]`，Light 对应 low。Fast 仅用于支持该档位的 CLI 会话，会增加用量。桌面端仅传模型和强度，速度继承服务端设置。

手机按引擎和完整工作目录分别归组 CLI 主会话。Antigravity 以 `agySource=cli` 为准，Codex 以 `codexDesktop=false` 为准，来源未知时保留原有归组。Claude Code 和 DeepSeek 当前仅接入 CLI。Codex 的 `source` 为 `subagent` 字符串或含该键的对象时过滤；单独的 `forked_from_id` 不代表子 Agent。

Codex 桌面会话可选字段 `codexDesktop` 标识桌面线程。桥接服务只读查询本机 state_5.sqlite 和桌面旧版项目映射，优先采用明确的项目归属。未绑定项目的会话按工作目录匹配最深的项目根目录，同目录优先主根目录，再按桌面项目顺序选择。明确无项目、手机选择仅使用文件夹或没有匹配项目时显示「最近」。返回 `desktopProjectId` 和 `desktopProjectName`，空 ID 表示「最近」。缺少字段时仍按 projectPath 分组，实际执行目录不变。

桌面会话列表同时读取活动日志和未归档的桌面线程索引，保留手机单独归档的设置。仅存在于索引中的会话按需从 thread_history_1.sqlite 读取用户和助手文字，不回放工具执行过程。WebSocket 快照返回全部可见会话。为兼容已安装的 iOS 和 watchOS，携带 X-Client-Platform 为 ios 或 watchos 且 limit=160 的列表请求视为全量同步。其他显式 limit 仍限制条数，先筛选客户端支持的引擎再截取。

### 在 Codex 桌面项目中新建

已配对客户端或本机管理员访问 `GET /api/v1/codex-projects`，返回 `{"projects":[{"id":"...","name":"项目名称","roots":["/work"]}]}`。经本机 Codex 实验性 `project/list` 分页获取，省略没有目录的项目。

`POST /api/v1/conversations` 选择 `provider=codex`、`target=desktop` 且指定 `cwd` 时可传字符串 `codexProject`。

- `auto`（默认）按路径边界选择最长项目根。同一层级多个项目需明确选择，未命中仅使用目录。
- `id:<项目 ID>` 指定真实项目。工作目录可以是该项目的任意根目录或其子目录。
- `folder` 仅指定工作目录，不关联桌面项目。
- `create` 仅在没有匹配项目时调用 `project/create`，使用文件夹名并按路径生成幂等键。创建后会话失败时项目可能已经存在，请刷新再选。

桥接在同一连接内用 `thread/start` 传递工作目录和项目 ID，核对两者后才用 `turn/start` 发送一次首条消息。超时或桌面未确认返回 409 `CODEX_PROJECT_FAILED`，先刷新项目和会话，避免重复发送。未选择目录时仍使用默认桌面新建方式。不会写入桌面数据库或调整历史会话。

### 技能菜单

已配对客户端请求 `GET /api/v1/skills?provider=codex`，可加 `refresh=1` 跳过当前引擎的 60 秒缓存。`provider` 支持 `antigravity`、`codex`、`deepseek`、`claude`，其他值返回参数错误。旧客户端省略该字段时保留原有的合并列表。

响应包含 `fetchedAt` 和 `skills`。每项返回 `provider`、`name`、`description`、`source`、`featured`。同名项在各引擎内去重。Antigravity 扫描本机未明确禁用的插件和用户技能目录，Codex 扫描 Codex 主目录下的 skills 和 ~/.agents/skills，DeepSeek 扫描 DSH 主目录下的 skills，Claude Code 扫描 CLAUDE_CONFIG_DIR（默认 ~/.claude）下的 skills。发现技能只表示存在安装文件，执行仍依赖引擎及其运行环境。

手机仅展示与当前引擎明确匹配的项。未连接、请求失败、空列表或旧服务缺少引擎信息时不填充预设技能。技能选择只插入草稿，不自动提交或启动任务。

### 运行中追加消息

已配对设备调用 `POST /api/v1/conversations/{id}/followup`。`text`、`images`、`model` 与发送消息接口一致；Claude Code 会话还支持可选字段 `permissionMode`（`default` / `acceptEdits` / `plan` / `dontAsk`）。必填字段 `delivery` 仅支持以下值。

- `append` 用于 Antigravity 桌面会话（`agyStopMode == "request"`）。运行中直接通过桌面端 `agentapi send-message --as-user`（或中继 `/send-message`）将追加消息投递到当前会话队列，与 Antigravity 桌面端运行中追加一致；若送达前会话已变为空闲，自动退化为普通发送。
- `steer` 向 Codex Desktop 当前轮次发送 `turn/steer`，使用 `expectedTurnId` 校验轮次，沿用当前模型。
- `takeover` 用于 Codex Desktop。必须传入用户确认时的 `expectedTurnId`，取自会话摘要可选字段 `codexTurnId`。先按下文中断，再检查原线程空闲且旧客户端已退出，最后通过桌面服务在原线程发送一次。成功表示已启动续聊，不保证模型回复。中断与续聊是两次操作，不具备原子性。
- `restart` 仅用于桥接持有的独立任务。终止旧进程，在本次请求内等待退出，确认会话空闲后直接发送一次。等待超过 5 秒或状态异常则报错，不再投递。

旧版 `queue` 和 `clear` 请求会被拒绝。Antigravity 桌面任务运行时不接受追加，空闲后需手动发送。

### 连接与分支续聊

已配对客户端调用 `POST /api/v1/conversations/{id}/desktop-session`，仅接受已知 Codex 桌面会话。请求体必须显式指定 `action`，成功返回目标 `ConversationSummary`。

- `{"action":"resume"}` 通过本机 `thread/resume` 连接原线程，返回的 ID 必须和请求一致。不发送消息、不发出停止请求。
- Codex 的助手消息和工具记录可带 `codexTurnId`。已完成轮次的最终回答可带 `forkTurnId`。手机将同轮进度和工具折叠为执行过程，左滑或长按后确认发送 `{"action":"forkAt","turnId":"<forkTurnId>"}`。服务端核对回答属于当前线程，通过 `thread/fork` 的 `lastTurnId` 包含选中轮次，再确认分支末轮。未确认时不切换、不自动重试。原草稿留在原会话，文件不会回退。
- `{"action":"fork"}` 在用户确认后通过 `thread/fork` 创建继承上下文的新线程。返回不同的 ID，原线程继续保留。手机只复制草稿，用户手动发送。超时请刷新列表核对，重复请求可能创建多个分支。

连接原线程和创建分支在 Windows CLI 代理上最多等待 30 秒，直连本机套接字时最多等待 10 秒。超时返回 409 `THREAD_OPEN_FAILED`，不会自动重试。

桌面进程独占写入时恢复请求返回 409 `CODEX_WRITER_BUSY`，不删除锁、不结束进程、不自动分支。桌面续聊等待 CLI 确认线程，超时返回 504 `CODEX_RESUME_TIMEOUT`，客户端应保留草稿并核对实际结果。

### 停止 Codex 桌面轮次

已配对设备向 `POST /api/v1/conversations/{id}/cancel` 提交 `{"expectedTurnId":"当前轮次 ID"}`。桥接先比对会话摘要，再通过本机 Codex 的 `thread/turns/list` 检查最新一轮确为该 ID 且正在执行。调用 `turn/interrupt` 后须在 5 秒的控制请求期限内确认同一轮变为 `interrupted`，才返回 `cancelled: true`。不带此字段的原有取消流程保持不变。

中断和接管共用每会话互斥检查。轮次不符、重复操作、服务不支持或未确认结果时返回 409，不自动重试。中断已生效但续聊失败时请先刷新核对状态。该操作不锁定桌面，也不会回滚已经执行的命令。

### 停止 Antigravity 任务

`ConversationSummary.agySource` 可选，值为 `desktop` 或 `cli`。手机按目录单独展示 CLI 主会话。两端扫描均排除父会话 `.system_generated/subagents/<id>.json` 标记的子会话。标记迟到时通过 `conversation.deleted` 从列表移除，保留磁盘记录。

`ConversationSummary.agyStopMode` 为可选字段。当前桥接启动并持有的 agy CLI 子进程使用 `process`，桌面端使用 `request`。不受当前桥接管理的 CLI 和旧服务不显示停止按钮。

运行或等待审批时，已配对设备可调用 `POST /api/v1/conversations/{id}/cancel`。进程模式向对应子进程发送 SIGTERM，返回 `cancelled: true`，等待子进程退出。桌面模式需在手机确认，向该会话发送用户停止指令，返回 `requested: true` 只表示已请求。若检查时已空闲，则不发送指令。停止期间拒绝同一会话的待审批和后续 PreToolUse 调用，不改变其他会话的权限。

桌面端收到 Stop 空闲事件或同步到空闲状态后解除拦截。60 秒未确认则恢复常规审批和实际状态，可重新请求。已在执行的操作可能继续，桌面消息可能排队。无法送达时返回错误并解除拦截，已拒绝的审批不恢复。

### 主机额度

`GET /api/v1/usage?refresh=1` 强制刷新。响应的 `groups` 保留可用引擎的额度。可选字符串 `agyError` 单独说明 Antigravity 查询失败原因，即使 Codex 有数据也会返回。全部不可用时保留旧字段 `error`。客户端应仅在 Antigravity 视图显示 `agyError`。

### Codex 桌面连接不可用

显式选择桌面端新建，或向已识别的桌面会话续聊时，若桥接无法连接桌面控制套接字，返回 HTTP 503、`CODEX_DESKTOP_UNAVAILABLE`，不启动独立 CLI。用户可明确选择 CLI 新建独立会话。此规则同样适用于当前桥接尚未适配的 Windows 桌面连接方式。

### 桌面状态持续同步

桥接启动后每 3 秒从官方桌面接口同步会话状态，通过现有会话更新事件推送至手机，不依赖 Stop Hook 或消息文件继续变化。定时请求未完成时跳过重复轮询，失败保留既有状态并在下次重试，关闭桥接时清理计时器。最终回复文本本身不作为 idle 判据。

### Windows DeepSeek 启动

Windows 启动脚本保留 `DSH_BIN` 显式配置；未设置时可从运行中的 DeepSeek Harness 桌面程序发现非默认盘符的 CLI。首次启动桥接前应打开桌面程序，或设置 `DSH_BIN`。官方桌面 dsh.cmd 使用相邻 Electron 程序及原始参数数组启动，不经 CMD 拼接用户消息。

### 发送能力提示

status 和本地 overview 增加可选布尔字段 `codexDesktopAvailable`，表示当前桥接能否发现已支持的 Codex 桌面控制套接字。缺省表示旧桥接未知。客户端将实时连接状态及 CLI/桌面探测结果作为提示，不据此禁用 HTTP 发送；有选中主机及客户端时允许尝试，失败保留草稿。运行中发送策略和服务端实际能力校验保持不变；能力可用不表示登录、模型或网络请求必然成功。

Windows 的 Codex 控制端点通过目录枚举发现，避免 Node 对 AF_UNIX 端点 stat 返回 EACCES 导致误判；实际新建与续聊仍由原生 Codex CLI 验证连接。Windows 引导使用官方 `codex app-server proxy --sock` 传输 WebSocket，仍校验当前轮次，不开放额外端口。端点存在不代表模型网络可用。Windows 启动脚本仅在没有显式代理时为独立 Codex CLI 识别已启用的本机单地址 HTTP 代理。桌面模式使用已运行的 Codex 守护进程自身的网络环境，若直连超时，确认无活动任务后可在设置了 HTTPS_PROXY 的 PowerShell 中执行 `codex app-server daemon restart`。

### iOS 每台电脑的 Agent 偏好

配对资料 `HostProfile` 可选字段 `agentPreferences` 随本地资料保存，并随现有 Watch 配对资料同步。缺省时显示全部 Agent，默认 Antigravity，Antigravity 和 Codex 默认使用桌面模式。`hidden` 和 `cli` 是 Agent 标识数组，分别表示隐藏项和默认使用独立 CLI 的项，`preferred` 为默认新建来源。DeepSeek 固定使用 Harness，Claude Code 固定使用 CLI，支持对桥接持有的运行任务确认后停止并继续。显式筛选优先于默认来源。隐藏不删除历史、不改变服务端权限或待审批事项，HTTP 和 WebSocket 请求格式保持不变。

### 插件面板的会话与额度

本机管理面板支持 `GET /api/v1/local/usage`，与已配对设备的 `GET /api/v1/usage` 返回相同结构，支持 `refresh=1`。仅限现有本机管理权限。Codex 显示最近会话上报的额度，Antigravity 使用 CLI 查询，DeepSeek 和 Claude Code 暂无独立额度来源。

会话默认按项目分组，可切换到时间排序。浏览器按 bridgeId 记录视图与折叠状态。新建任务沿用当前引擎筛选，可显式指定桌面或 CLI 及模型。模型未选择时省略 model，由电脑端决定。追问可单独选择模型。Codex 仅独立 CLI 提供 Fast。

### 会话同步范围

iOS 默认同步最近一个月，支持最近三个月、半年、一年或全部。客户端按公历月份计算起点，在 WebSocket 握手和 GET /api/v1/conversations 请求中使用可选请求头 `X-Conversation-Since`（Unix 毫秒，含边界），全部模式省略此头。服务端先按 updatedAt 筛选再应用条数限制，非空闲或有待审批项的会话始终保留。手机对增量更新和旧版主机的返回值同样筛选。设置仅保存在当前手机，切换范围会重新获取快照，不改变归档或删除任何会话。


## 只读 Git 提交记录（Git Log & Commit Detail）

- `GET /api/v1/git/log?path=<dir>&limit=30&skip=0`：仅允许读取允许工作区目录内的只读 Git 历史，返回 `{ isGitRepo, repoRoot, name, branch, dirtyCount, commits: [{ hash, shortHash, author, date, subject, refs }], hasMore }`；非 Git 目录返回 `isGitRepo: false`。
- `GET /api/v1/git/commit?path=<dir>&hash=<sha>`：校验十六进制提交哈希并返回 `{ hash, shortHash, author, date, subject, body, files: [{ path, additions, deletions, binary }], totalAdditions, totalDeletions, diff, diffTruncated }`；自动屏蔽 `.env`、证书私钥等敏感文件的 diff 内容，且差异文本默认截断在 120 KB 以内。

### Codex 桌面运行状态恢复

桥接启动和后台刷新时通过本地桌面服务查询已加载线程、活动状态及当前轮次。长时间没有日志更新的桌面任务仍可恢复为 running。普通续聊前会再次核对目标线程，若已有活动轮次则返回 HTTP 409（CONVERSATION_BUSY），保留手机草稿，不自动重发或中断原任务。引导优先使用已核实的 codexTurnId。
