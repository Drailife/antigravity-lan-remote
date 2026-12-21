# Antigravity LAN Remote (`antigravity-lan-remote`)

一款运行在**局域网内**（零 Google 中继依赖、不挑代理节点）的 **Antigravity 远程监控与操控系统**，由三部分组成：

1. **Mac 端 Antigravity 插件（Plugin）**：基于 Antigravity 官方 **Sidecar + Lifecycle Hooks + `agentapi` + `ConversationService` + 可选 MCP**，在本机局域网暴露 HTTP/WebSocket 桥接服务与 Bonjour 服务发现。
2. **iOS App（iPhone）**：实时查看 Antigravity 会话状态与流式输出、审批工具执行、向现有会话发送追问、发起新任务、管理自动放行/审批过滤规则。
3. **watchOS App（Apple Watch）**：抬腕查看运行进度、接收任务完成/阻塞提醒、**一键点击 `Approve` / `Deny` / `回电脑审`**、语音回复追问。

> [!NOTE]
> 已按 Phase 1–4 完成全栈实现（Mac 插件 Sidecar + Hooks + MCP `ask_remote_user` + Aux Pane Web UI + `apple/Shared` SwiftPM + iOS / watchOS / WidgetKit 表盘组件）。接口契约见 [`SPEC.md`](./SPEC.md) 与 `docs/`。

## 快速开始与验证

### 1. 运行自动化测试

```bash
# Mac 端 Sidecar、Hooks 与 MCP 单元测试 + 端到端测试（28 项，零外部 npm 依赖）
./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs

# Apple Shared Swift Package 单元测试（17 项，Swift 6）
cd apple/Shared && swift test
```

### 2. 安装 Mac 端 Antigravity 插件

```bash
# 默认软链安装至 ~/.gemini/config/plugins/antigravity-lan-remote 并安全备份/合并 config.json
./scripts/install-plugin.sh --symlink

# 如需通过手机发起新会话（agentapi new-conversation），可指定默认 projectId：
./scripts/install-plugin.sh --symlink --project-id <your-project-id>

# 卸载：
./scripts/uninstall-plugin.sh
```

重启或重载 Antigravity 后，右侧 Aux Pane 将出现 **LAN Remote** 面板（也可直接访问 `http://127.0.0.1:18765`），点击 **添加设备** 即可展示二维码与 6 位配对码。

### 3. 生成并运行 iOS + watchOS 工程

```bash
cd apple
xcodegen generate
open AntigravityLANRemote.xcodeproj
```

> 若尚未安装 `xcodegen`，可通过 `brew install xcodegen` 安装；本地 SwiftPM 模块（`apple/Shared`）与三端 SwiftUI 源码均已在 Swift 6 严格并发模式下通过 iOS 17+ / watchOS 10+ SDK 编译检查。

## 文档索引

| 文档 | 内容说明 |
| :--- | :--- |
| [`AGENTS.md`](./AGENTS.md) | 给接手 Agent 的开发准则、环境信息、严格约束与验收要求 |
| [`docs/PRD.md`](./docs/PRD.md) | 产品需求、核心使用场景（P0/P1/P2）、过滤策略与安全模型 |
| [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) | 整体架构与 Antigravity 官方插件/Sidecar/Hook/`agentapi`/MCP 精确规范 |
| [`docs/PROTOCOL.md`](./docs/PROTOCOL.md) | Mac Sidecar ↔ iOS / watchOS 的 REST API、WebSocket 事件与审批状态机 |
| [`docs/IOS_WATCH_SPEC.md`](./docs/IOS_WATCH_SPEC.md) | iOS + Apple Watch 架构（含 WatchConnectivity 与直连策略）、页面设计与交互规范 |
| [`docs/IMPLEMENTATION_PLAN.md`](./docs/IMPLEMENTATION_PLAN.md) | 分阶段里程碑（Phase 1–4）、任务拆解与可验证的验收标准 |

## 目标仓库目录结构（供实现阶段参考）

```text
antigravity-lan-remote/
├── README.md
├── AGENTS.md
├── docs/
│   ├── PRD.md
│   ├── ARCHITECTURE.md
│   ├── PROTOCOL.md
│   ├── IOS_WATCH_SPEC.md
│   └── IMPLEMENTATION_PLAN.md
├── plugin/                          # Antigravity 插件本体（可安装至 ~/.gemini/config/plugins/）
│   ├── plugin.json
│   ├── hooks.json
│   ├── mcp_config.json              # Phase 4: 可选 ask_remote_user MCP 工具
│   ├── rules/
│   │   └── AGENTS.md
│   ├── hooks/
│   │   ├── pre-tool-use.mjs
│   │   ├── post-tool-use.mjs
│   │   └── stop.mjs
│   └── sidecars/
│       └── lan-bridge/
│           ├── sidecar.json
│           ├── package.json
│           └── src/
└── apple/                           # iOS + watchOS 工程（SwiftUI + SwiftPM / XcodeGen）
    ├── project.yml                  # 推荐使用 XcodeGen 声明，避免手改 .xcodeproj
    ├── Shared/                      # 跨 iOS / watchOS 共享模型、协议、加密与状态机
    ├── iOSApp/                      # iPhone 客户端
    └── WatchApp/                    # Apple Watch 客户端 + WidgetKit 表盘组件
```
