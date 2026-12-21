# AGENTS.md — 接手开发 Agent 工作指南

欢迎接手 `antigravity-lan-remote` 项目。本文档定义了本项目的**硬性约束、已验证的 Antigravity 运行时事实、本机工具链现状与开发规范**，开始写代码前务必通读。

## 1. 核心设计目标（不可偏离）

1. **纯局域网可控，零云端中继依赖**：Mac Sidecar ↔ iPhone / Apple Watch 必须能在局域网 Wi-Fi 下直接通信（同时兼容 Tailscale / WireGuard 等私网 IP 直连），不依赖 Google Remote Control、不依赖特定代理节点。
2. **严格使用 Antigravity 官方公开扩展机制**：
   - 必须使用官方的 **Plugin (`plugin.json`) + Sidecar (`sidecar.json`) + Lifecycle Hooks (`hooks.json`) + `agentapi` + `product.v1.ConversationService` + MCP (`mcp_config.json`)**。
   - **禁止**逆向或劫持 Antigravity 私有内部 RPC、禁止通过 UI 自动化脚本（如模拟点击 Accessibility）去强点桌面端弹窗、禁止绕过 Antigravity 沙盒或权限机制。
3. **安全默认**：
   - 局域网服务必须要求配对鉴权（首次通过二维码 / 6 位配对码换取长期 Bearer Token），绝不允许未鉴权设备远程执行 `Approve` 或发送指令。
   - Hook 审批超时或 Sidecar 不可达时，**默认回退为 `{"decision": "ask"}`**（交回 Mac 桌面确认），**绝不可静默返回 `"allow"`**。

## 2. 本机环境与工具链现状（已于 2026-12-08 验证）

开发时请留意本机实际环境：

- **OS / 架构**：macOS（Apple Silicon `arm64`）
- **Antigravity**：桌面版 Antigravity 2.0（`v2.38.0`），插件目录 `~/.gemini/config/plugins/`，运行数据目录 `~/.gemini/antigravity/`
- **Node.js**：已通过 `nvm` 安装 `v26.14.0`（`/Users/troyng/.nvm/versions/node/v26.14.0/bin/node`）
  - ⚠️ **重要坑点**：Antigravity 启动 Sidecar 或 Hook 时，子进程的 `PATH` 可能不包含 `nvm` 路径！因此插件脚本和 `sidecar.json` 启动入口必须处理 `node` 路径探测（例如用小型 `sh` launcher 解析 `nvm` / `/opt/homebrew/bin` / `/usr/local/bin` 中的 `node`，或使用本机绝对路径配置），切勿假设裸 `node` 一定在默认 `PATH` 中。
- **Python**：系统自带 `Python 3.9.6`（`/usr/bin/python3`）
- **Swift / Xcode**：
  - 当前机器已安装 Command Line Tools（`Apple Swift 6.4.2`），**但 `/Applications/Xcode.app` 尚未安装**。
  - 因此在 Phase 2/3 开发 iOS + watchOS 工程时：
    - 优先使用 **Swift Package (`Shared` 模块)** + **XcodeGen (`project.yml`)** 组织代码，保证所有纯 Swift 共享逻辑（协议编解码、审批状态机、鉴权、Mock 测试）可直接在终端通过 `swift test` 验证；
    - 编译真机/模拟器 `.app` 时若检测到缺少完整版 `Xcode.app`，需明确提示用户安装 Xcode（及 watchOS SDK），不要尝试伪造构建结果。

## 3. Antigravity 已验证的官方能力速查

完整细节见 [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md)，这里列出最关键的事实（避免踩坑）：

| 能力 | 官方机制 | 关键注意事项 |
| :--- | :--- | :--- |
| 远程审批（Approve / Deny） | `PreToolUse` Hook | 同步阻塞等待；输出 `{"decision": "allow" \| "deny" \| "ask" \| "force_ask"}`；支持自定义 `timeout`（秒） |
| 任务完成/异常通知 & 续跑 | `Stop` Hook | 可读取 `terminationReason`、`fullyIdle`、`continuationActive`；输出 `{"decision": "continue", "reason": "..."}` 可继续对话 |
| 向现有桌面会话发消息 | Sidecar 内置 `agentapi send-message <conversation_id> <prompt>` | 仅 Sidecar 进程 `PATH` 中自动注入 `agentapi` |
| 新建桌面会话并执行 | `agentapi new-conversation <prompt>` 或 `ConversationService/CreateConversation` | 使用 `agentapi new-conversation` 时，必须在 `~/.gemini/config/config.json` 中为该 Sidecar 配置 `projectId` |
| 列出会话 & 运行状态 | `ConversationService` (`ListConversations` / `GetConversation`) + 只读监听 `transcript.jsonl` | 仅只读解析 `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`，绝不修改该文件 |
| 远程多选题 / 方案确认 | 插件内置 MCP 工具（如 `ask_remote_user`）+ `rules/AGENTS.md` | 弥补 `PreToolUse` 无法回答原生 `ask_question` 选项的缺口 |

## 4. 推荐开发顺序（严格按 Phase 推进）

请遵循 [`docs/IMPLEMENTATION_PLAN.md`](./docs/IMPLEMENTATION_PLAN.md)：

1. **先做 Phase 1（Mac 插件 + Sidecar + Hooks）并用自动化测试 + 浏览器调试页跑通完整闭环**——在写任何 SwiftUI 界面之前，先确保 Mac 端能独立通过 HTTP/WebSocket 完成审批拦截、放行、拒绝、超时回退、会话同步和发消息。
2. **再做 Phase 2（Shared Swift Package + iOS App MVP）**——先用 `swift test` 测通 `Shared` 网络/状态机层，再搭建 iPhone 界面。
3. **再做 Phase 3（watchOS App + WatchConnectivity + 抬腕通知审批）**——重点保证低延迟、单手操作体验与断网容错。
4. **最后做 Phase 4（MCP 问答工具、规则编辑器、Tailscale 引导与安全加固）**。

## 5. 代码质量与协作规范

- **协议单一事实来源**：任何 API / WebSocket 字段变更必须同步更新 [`docs/PROTOCOL.md`](./docs/PROTOCOL.md)。
- **Hook 脚本极简且零重依赖**：`hooks/*.mjs` 每次工具调用都会冷启动，必须使用 Node 内置模块（`node:http` / `node:fs`），启动到发请求耗时 < 30ms，绝不引入臃肿 npm 依赖。
- **不破坏用户现有配置**：安装脚本写入 `~/.gemini/config/config.json` 时必须做 JSON 合并与备份，不得覆盖用户已有的插件或 Sidecar 配置。
- **端到端验证**：每个 Phase 结束前必须跑通对应的验收清单（见 `docs/IMPLEMENTATION_PLAN.md`）。
