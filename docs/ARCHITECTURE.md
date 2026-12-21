# 系统架构与 Antigravity 集成规范（ARCHITECTURE.md）

本文档定义 Mac 端 Antigravity 插件、本地 Sidecar 服务、Lifecycle Hooks、会话数据读取以及可选 MCP 工具的**精确技术契约**。所有 Antigravity 规范均基于 Antigravity 2.0（`v2.38.0`）官方文档与本机验证结果。

---

## 1. 整体架构图

```mermaid
flowchart TB
  subgraph Mac["Mac Host (Antigravity 2.0)"]
    AGY["Antigravity Language Server"]
    HOOKS["Lifecycle Hooks\n(PreToolUse / PostToolUse / Stop)"]
    SIDECAR["Sidecar: lan-bridge\n(Node.js HTTP + WS + Bonjour)"]
    MCP["Optional MCP Server\n(ask_remote_user)"]
    FILES["Read-only Local Files\n(transcript.jsonl / summaries)"]
    AGENTAPI["agentapi CLI\n(new-conversation / send-message)"]

    AGY -- "stdin/stdout JSON\n(sync blocking)" --> HOOKS
    HOOKS -- "HTTP POST (localhost)\nlong-poll" --> SIDECAR
    SIDECAR -- "spawn" --> AGENTAPI
    AGENTAPI --> AGY
    SIDECAR -- "fs.watch (read-only)" --> FILES
    AGY -- "stdio MCP" --> MCP
    MCP -- "HTTP POST (localhost)" --> SIDECAR
  end

  subgraph LAN["Local Network (Wi-Fi / Tailscale)"]
    MDNS["Bonjour _agyremote._tcp"]
    WS["HTTP REST + WebSocket\nBearer Token Auth"]
  end

  subgraph Apple["Apple Ecosystem"]
    IOS["iPhone App (SwiftUI)\nNWBrowser + WS + UNUserNotification"]
    WATCH["Apple Watch App (SwiftUI)\nDirect LAN WS + WatchConnectivity"]
    IOS <--> |"WCSession\n(Token sync / Relay fallback)"| WATCH
  end

  SIDECAR --- MDNS
  SIDECAR --- WS
  WS <--> IOS
  WS <--> WATCH
```

---

## 2. Antigravity 插件目录与清单规范

插件源码位于本仓库 `plugin/` 目录，安装后部署（或软链）到 `~/.gemini/config/plugins/antigravity-lan-remote/`。

```text
plugin/
├── plugin.json                     # 插件元数据清单
├── hooks.json                      # 必须直接放在插件根目录！
├── mcp_config.json                 # Phase 4 可选：远程问答 MCP
├── rules/
│   └── AGENTS.md                   # 可选：引导 Agent 使用远程问答 MCP
├── hooks/
│   ├── run-node.sh                 # 统一 Node 路径查找包装器（兼容 nvm / homebrew）
│   ├── pre-tool-use.mjs
│   ├── post-tool-use.mjs
│   └── stop.mjs
└── sidecars/
    └── lan-bridge/
        ├── sidecar.json            # Sidecar 清单
        ├── run-bridge.sh           # Node 路径查找 + 启动入口
        ├── package.json
        └── src/
            ├── server.mjs          # HTTP + WebSocket 服务
            ├── bonjour.mjs         # mDNS 广播（macOS 可用 dns-sd 或 bonjour-service）
            ├── approvals.mjs       # 审批队列、过滤规则引擎、超时回退
            ├── conversations.mjs   # transcript 监控 + agentapi 封装
            ├── auth.mjs            # 配对码、设备 Token、撤销列表
            └── ui/                 # 内置 Web 管理/配对页（展示二维码 & 调试审批）
```

### 2.1 `plugin.json`

```json
{
  "name": "antigravity-lan-remote",
  "display_name": "Antigravity LAN Remote",
  "description": "Local network bridge for iOS and Apple Watch remote monitoring and tool approval.",
  "version": "0.1.0"
}
```

### 2.2 `sidecars/lan-bridge/sidecar.json`

基于 Antigravity 官方 Sidecar 规范（已验证与本机 `antigravity-pulse`、`android-cli-plugin` 一致）：

```json
{
  "display_name": "LAN Remote Bridge",
  "description": "Local HTTP/WebSocket bridge for iOS and Apple Watch remote control and approval.",
  "command": "/bin/sh",
  "args": ["./run-bridge.sh"],
  "restart_policy": "always",
  "has_web_ui": true,
  "ui_config": {
    "display_name": "LAN Remote",
    "views": [
      {
        "path": "/",
        "entrypoint": "SIDECAR_UI_ENTRYPOINT_AUX_PANE",
        "title": "LAN Remote Pairing & Status"
      }
    ]
  }
}
```

> [!IMPORTANT]
> **Sidecar 启用与运行时目录规则**：
> 1. Sidecar 默认不会自动运行，必须在 `~/.gemini/config/config.json` 中显式启用，并配置 `projectId`（供 `agentapi new-conversation` 使用）：
>    ```json
>    {
>      "sidecars": {
>        "antigravity-lan-remote/lan-bridge": {
>          "enabled": true,
>          "projectId": "<optional-default-project-id>"
>        }
>      }
>    }
>    ```
> 2. Antigravity 为 Sidecar 注入环境变量 `ANTIGRAVITY_EXECUTABLE_DATA_DIR`，指向 `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data/`。
> 3. **持久化状态（设备 Token、审批规则、Bridge 端口发现文件 `bridge-runtime.json`）** 应写入 `ANTIGRAVITY_EXECUTABLE_DATA_DIR`（以及约定一个固定路径如 `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data/runtime.json`，以便 Hook 脚本能瞬间读到 Bridge 的本地端口和内部 IPC 密钥）。
> 4. Sidecar 附带一个极简 Web 管理面板（`has_web_ui: true`），直接在 Antigravity 桌面右侧 Aux Pane 里显示**配对二维码、6 位配对码、已连接设备列表、远程审批总开关（在桌/离开模式）**，体验极佳！

### 2.3 Node 路径兼容包装器（`run-node.sh` / `run-bridge.sh`）

由于 Antigravity 启动子进程时可能不加载用户的 `.zshrc` / `nvm`，包装脚本必须按以下顺序查找 `node`：
1. `command -v node`
2. `/opt/homebrew/bin/node`、`/usr/local/bin/node`
3. `$HOME/.nvm/versions/node/*/bin/node`（取最新版本）
4. 若未找到，Hook 必须立即输出 `{"decision": "ask"}` 并退出 0（确保绝不卡死 Agent）。

---

## 3. Lifecycle Hooks 精确契约（`hooks.json`）

> ⚠️ 原生插件必须将 `hooks.json` 放在插件根目录（`plugin/hooks.json`）。所有 stdin/stdout JSON 键名必须使用 **camelCase**。

### 3.1 `hooks.json` 配置

```json
{
  "lan-remote-approval": {
    "enabled": true,
    "PreToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "./hooks/run-node.sh ./hooks/pre-tool-use.mjs",
            "timeout": 180
          }
        ]
      }
    ],
    "PostToolUse": [
      {
        "matcher": "*",
        "hooks": [
          {
            "type": "command",
            "command": "./hooks/run-node.sh ./hooks/post-tool-use.mjs",
            "timeout": 5
          }
        ]
      }
    ],
    "Stop": [
      {
        "type": "command",
        "command": "./hooks/run-node.sh ./hooks/stop.mjs",
        "timeout": 10
      }
    ]
  }
}
```

### 3.2 `PreToolUse` 执行逻辑与防坑要点

**输入（stdin）**：
```json
{
  "conversationId": "ec33ebf9-0cba-4100-8142-c61503f6c587",
  "workspacePaths": ["/Users/troyng/Project/XbotGo-Android"],
  "transcriptPath": "/Users/troyng/.gemini/antigravity/brain/.../transcript.jsonl",
  "artifactDirectoryPath": "/Users/troyng/.gemini/antigravity/brain/...",
  "modelName": "auto",
  "lastUserInput": "Run gradle test",
  "hookEventName": "PreToolUse",
  "cwd": "/Users/troyng/Project/XbotGo-Android",
  "stepIdx": 19,
  "toolCall": {
    "id": "toolu_01",
    "name": "run_command",
    "args": {
      "CommandLine": "./gradlew test"
    }
  }
}
```

**执行流程**：
1. 读取本地 `runtime.json`（获取 Sidecar 本地监听端口 `127.0.0.1:<ipcPort>` 与 `ipcSecret`）。若文件不存在或 Sidecar 不可达 → 立即输出 `{"decision": "ask"}` 退出。
2. 将 `PreToolUse` 请求 POST 到 Sidecar 内部端点 `POST http://127.0.0.1:<ipcPort>/internal/hooks/pre-tool-use`（带 155s 软超时，小于 `hooks.json` 的 180s 硬超时）。
3. Sidecar 内部**规则引擎**先做本地判定（< 2ms）：
   - **当前处于“在桌模式”（Desk Mode）或无任何在线配对客户端**：直接返回 `{"decision": "ask"}`（零延迟不阻塞电脑工作）。
   - **命中自动放行规则**（例如只读工具 `read_file`、`update_focus`、`update_steps`、`search_web`，或白名单只读命令如 `git status`、`ls`）：直接返回 `{"decision": "allow"}`（或若用户在桌面端想自己控制，可配置为 `"ask"`）。
   - **命中硬拒绝黑名单**（用户自定义极高危命令）：直接返回 `{"decision": "deny", "reason": "Blocked by LAN Remote policy"}`。
   - **需要人工审批**：创建一条 `ApprovalRequest`（状态 `PENDING`），通过 WebSocket 广播给所有已连接的 iPhone / Apple Watch，挂起 HTTP 响应等待决策。
4. 客户端点击决定后，Sidecar 立即结束长连接并返回：
   - 批准：`{"decision": "allow", "reason": "Approved on Apple Watch"}`
   - 拒绝：`{"decision": "deny", "reason": "Denied on Apple Watch: <optional note>"}`
   - 转回电脑 / 软超时（默认 120s）：`{"decision": "ask", "reason": "Deferred to Mac"}`
5. Hook 脚本将 JSON 原样打印到 `stdout` 并 `exit 0`。

### 3.3 `PostToolUse` 与 `Stop`

- **`PostToolUse`**：Fire-and-forget 上报工具执行完成与 `error`（超时 2s，失败直接吞掉并输出 `{}`，绝不拖慢 Agent）。用于实时刷新手机/手表上的工具执行状态徽章。
- **`Stop`**：读取 `terminationReason`、`error`、`fullyIdle`、`continuationActive`，上报给 Sidecar，触发手机/手表“任务完成 / 异常中断”推送通知，输出 `{}`。
  - *注意*：Phase 1 中 `Stop` 仅做通知，不做长时间阻塞；追问一律通过更可靠的 `agentapi send-message` 发起。

---

## 4. 与 Antigravity 会话系统的对接方式

Sidecar 通过以下三种**官方支持**的方式与 Antigravity 桌面端保持同步：

### 4.1 发送消息与新建会话：`agentapi` CLI（官方 Sidecar 专供）

Antigravity 会自动将 `agentapi` 注入到 Sidecar 进程的 `PATH` 中：
- **向现有会话追加消息**：
  ```bash
  agentapi send-message "<conversation_id>" "<prompt>"
  ```
- **新建会话并开始执行**：
  ```bash
  agentapi new-conversation "<prompt>"
  ```
  > 需注意：`agentapi new-conversation` 要求在 `~/.gemini/config/config.json` 中为该 Sidecar 配置了 `projectId`；实现时应同时检查执行退出码与 stderr，并在 UI 引导用户配置默认项目。

### 4.2 会话元数据与实时聊天流（只读）

1. **会话列表与摘要**：
   - 若 Sidecar 环境中注入了 `ANTIGRAVITY_LS_ADDRESS` 与 `ANTIGRAVITY_CSRF_TOKEN`，优先通过 `POST http://$ANTIGRAVITY_LS_ADDRESS/product.v1.ConversationService/ListConversations` 与 `GetConversation` 获取权威状态（`runState`、`summary`、`annotations`）。
   - 同时支持**只读回退数据源**：扫描 `~/.gemini/antigravity/brain/<conversation-id>/.system_generated/logs/transcript.jsonl`（mtime 排序 + 增量 tail 读取），以及结合 Hook 上报的 `conversationId` / `workspacePaths` / `lastUserInput` / `runState` 维护内存实时索引。
2. **实时流式 Transcript**：
   - 使用 `fs.watch` + 文件偏移量（byte offset）增量读取 `transcript.jsonl`，只解析新增行并映射为精简的 `TranscriptEvent`（用户消息、助手正文、工具调用摘要、错误），通过 WebSocket 增量推送（`transcript.delta`）给订阅该会话的客户端。
   - 严禁修改、截断或加锁 `transcript.jsonl`。

---

## 5. 可选 MCP 工具（Phase 4：`ask_remote_user`）

由于 `PreToolUse` Hook 只能控制工具的 `allow` / `deny` / `ask`，无法回答原生 `ask_question` 弹窗的选项，Phase 4 可在插件内增加一个轻量 Stdio MCP Server（`mcp_config.json`）：
- 暴露工具 `ask_remote_user(question: string, options: string[], allowFreeText?: boolean, timeoutSec?: number)`。
- 调用时 POST 到本地 Sidecar → 推送选择题卡片到手机和手表 → 等待用户点选或语音输入 → 直接把答案作为 MCP Tool Result 返回给 Agent。
- 搭配 `plugin/rules/AGENTS.md`（仅在检测到远程模式开启时引导 Agent 优先使用）。

---

## 6. 局域网网络、发现与安全设计

### 6.1 双端口隔离架构
1. **内部 IPC 端口**（仅绑定 `127.0.0.1`，动态端口 + 随机 32 字节 `ipcSecret`）：
   - 仅限本机 `hooks/*.mjs` 和 MCP Server 访问，信息写入权限 `0600` 的 `runtime.json`。
2. **局域网服务端口**（默认绑定 `0.0.0.0:18765`，可配置）：
   - 对外提供 REST API、WebSocket (`/ws`) 与 Aux Pane Web UI。
   - 通过 macOS `dns-sd -R`（或 Node Bonjour 库）广播服务类型 `_agyremote._tcp`，TXT 记录包含：`ver=1`、`host=<MacName>`、`id=<bridgeId>`（**不包含任何密钥**）。

### 6.2 配对与鉴权流程
1. 用户在 Antigravity 右侧 Aux Pane（或 `http://127.0.0.1:18765`）点击 **“添加设备”**。
2. Sidecar 生成一个 120 秒有效的 `pairCode`（6 位数字）与二维码 payload：`agyremote://pair?host=<ip>&port=18765&code=123456&fp=<bridgeId>`。
3. iPhone 扫二维码或通过 Bonjour 发现后输入 6 位码，调用 `POST /api/v1/pair` 提交 `pairCode`、`deviceName`、`deviceType`、`devicePublicId`。
4. Sidecar 校验通过后生成 256-bit 随机 `deviceToken`，以 SHA-256 哈希持久化存储于 `devices.json`，明文返回给 iPhone 一次。
5. iPhone 将 `deviceToken` 存入 **iOS Keychain**，并通过 `WatchConnectivity`（`updateApplicationContext`）自动同步给配对的 Apple Watch（Watch 同样存 Keychain）。
6. 后续所有 REST 请求带 `Authorization: Bearer <deviceToken>`，WebSocket 握手通过 Header（`Authorization: Bearer <token>`）鉴权。
7. Sidecar 默认校验来源 IP 属于私有网段（`127.0.0.0/8`、`10.0.0.0/8`、`172.16.0.0/12`、`192.168.0.0/16`、`100.64.0.0/10`、`fc00::/7`、`fe80::/10`），防止误暴露到公网。
