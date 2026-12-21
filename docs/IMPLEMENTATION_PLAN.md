# 分阶段实现计划与验收标准（IMPLEMENTATION_PLAN.md）

接手开发的 Agent 必须按以下 **4 个 Phase 顺序推进**，每完成一个 Phase 并通过全部验收条件后，再进入下一阶段。

---

## Phase 1：Mac 端 Antigravity 插件（Sidecar + Hooks + 调试 UI）

**目标**：在不依赖任何 iOS/watchOS 代码的情况下，先把 Mac 端完整的局域网桥接、审批拦截、放行/拒绝/超时回退、会话同步与 `agentapi` 发消息全部跑通并测试通过。

### 任务拆解
1. 初始化 `plugin/` 目录与清单：`plugin.json`、`hooks.json`、`sidecars/lan-bridge/sidecar.json`。
2. 编写 `run-node.sh` / `run-bridge.sh`：可靠探测本机 Node.js（兼容 `nvm` / Homebrew / 系统路径），找不到时 Hook 优雅降级输出 `{"decision": "ask"}`。
3. 实现 Sidecar 核心模块（Node.js ESM，尽量零外部重依赖，仅在必要时引入轻量 WebSocket 库如 `ws`）：
   - `auth.mjs`：配对码生成（120s 有效、5 次锁定）、Bearer Token 签发（SHA-256 存盘）、私有网段 IP 校验。
   - `approvals.mjs`：过滤规则引擎（只读白名单 / 需审批 / 高危黑名单）、审批队列状态机、并发去重（409）、软超时自动回退 `ask`、脱敏预览。
   - `conversations.mjs`：优先调用 `ConversationService`，兼容只读扫描 `~/.gemini/antigravity/brain/*/transcript.jsonl` 增量流式解析，封装 `agentapi send-message` 与 `agentapi new-conversation`。
   - `bonjour.mjs`：注册 `_agyremote._tcp` 局域网广播（macOS 可直接子进程调用系统自带 `/usr/bin/dns-sd -R`，零原生编译依赖）。
   - `server.mjs`：双端口服务（`127.0.0.1` 内部 IPC + `0.0.0.0:18765` LAN HTTP/WS）。
   - `ui/`：极简内置 Aux Pane 网页（展示配对二维码、6 位配对码、在桌/离开模式切换、已绑定设备管理、以及一个内置“模拟手表审批”测试面板）。
4. 实现 3 个 Hook 脚本：`pre-tool-use.mjs`、`post-tool-use.mjs`、`stop.mjs`。
5. 编写安装/卸载脚本 `scripts/install-plugin.sh`（将 `plugin/` 软链或复制到 `~/.gemini/config/plugins/antigravity-lan-remote`，安全合并更新 `~/.gemini/config/config.json` 启用 Sidecar，并自动备份原配置）。

### Phase 1 验收标准
- [ ] 单元测试覆盖：配对码过期/锁定、Token 鉴权、审批状态机并发（仅第一笔成功，第二笔 409）、软超时返回 `ask`、规则引擎白名单/高危分类、脱敏逻辑。
- [ ] Hook 健壮性测试：Sidecar 未运行时执行 `pre-tool-use.mjs`，必须在 200ms 内输出 `{"decision": "ask"}` 且退出码为 0。
- [ ] 端到端集成测试：启动 Sidecar → 用测试脚本模拟 iOS 客户端配对并连接 `/ws` → 触发 `pre-tool-use.mjs` 传入 `run_command` → 客户端收到 `approval.requested` → 客户端发送 `allow` / `deny` → `pre-tool-use.mjs` 精确输出对应 JSON。
- [ ] 局域网实测：同 Wi-Fi 下用手机 Safari 打开 `http://<mac-ip>:18765` 可完成配对并模拟一次真实 Antigravity 会话的工具审批。

---

## Phase 2：Apple 共享库（`Shared` SwiftPM）+ iOS App MVP

**目标**：建立可独立单测的 Swift 共享网络/协议层，并实现完整的 iPhone 客户端。

### 任务拆解
1. 创建 `apple/Shared` Swift Package：
   - DTO 模型（严格对齐 `docs/PROTOCOL.md`）+ Codable 编解码单测；
   - `LanBridgeClient`（REST + WebSocket 自动重连 + 心跳）；
   - `BonjourDiscovery`（`NWBrowser` 扫描 `_agyremote._tcp`）；
   - `KeychainStore` 与 `ApprovalStore`。
2. 编写 `apple/project.yml`（XcodeGen 配置）与 iOS / watchOS `Info.plist` 权限配置。
3. 实现 `apple/iOSApp`（SwiftUI）：
   - 首次引导与配对页（Bonjour 发现列表 + 二维码扫描 + 手动输入 IP/配对码）；
   - Approvals Tab（待审批卡片、风险标识、倒计时、Approve/Deny/Mac 操作、模式切换）；
   - Conversations Tab（会话列表、流式详情页、发追问、新建会话）；
   - Settings Tab（设备管理、过滤规则查看/开关、Watch 同步状态）；
   - 本地通知注册与 `AGY_APPROVAL_CATEGORY` 快捷操作按钮。

### Phase 2 验收标准
- [ ] `cd apple/Shared && swift test` 全部通过（含 Mock WebSocket / Mock HTTP 测试）。
- [ ] 安装完整版 Xcode 后，`xcodegen generate` 无报错，iOS Simulator / 真机编译通过。
- [ ] iPhone 真机在同 Wi-Fi 下自动发现 Mac，完成配对，收到 Antigravity 真实工具审批并点击 `Approve` 后 Mac 立即继续执行；在会话详情页发送追问能触发桌面端 Antigravity 响应。

---

## Phase 3：watchOS App + WatchConnectivity + 抬腕通知闭环

**目标**：实现 Apple Watch 独立/联动双通道审批与快捷监控。

### 任务拆解
1. 在 `iOSApp` 与 `WatchApp` 接入 `WatchConnectivityManager`：
   - iPhone 配对/切 Host 后自动 `updateApplicationContext` 同步凭证至 Watch；
   - Watch 直连局域网失败时自动通过 `WCSession.sendMessage` 经 iPhone 转发审批请求。
2. 实现 `apple/WatchApp`（SwiftUI for watchOS 10+）：
   - 首屏待审批队列（大号 Approve/Deny/Mac 按钮 + 倒计时 + 触觉反馈）；
   - 次屏活跃会话卡片 + 语音听写/快捷短语回复；
   - 网络状态指示（直连 LAN / 经 iPhone 转发 / 离线）。
3. 实现 `WatchComplications`（WidgetKit 表盘复杂功能，P1）：展示待审批角标与活跃任务数。

### Phase 3 验收标准
- [ ] iPhone 配对后无需手表手动输密码，Watch 自动拿到 Mac 凭证并连上局域网。
- [ ] 触发审批时手表收到震动，点击 `Approve` 后 Mac 端在 1 秒内继续执行；iPhone 界面同步清除该审批项。
- [ ] 关闭手表 Wi-Fi（仅保留蓝牙连 iPhone）时，点击 `Approve` 仍可通过 `WatchConnectivity` 兜底成功放行。

---

## Phase 4：进阶能力与体验打磨（P2）

1. **MCP 远程问答（`ask_remote_user`）**：
   - 在 `plugin/mcp_config.json` 注册轻量 Stdio MCP Server，将选择题/方案确认推至手机和手表。
   - 在 `plugin/rules/AGENTS.md` 中添加低侵入规则，仅在远程模式开启时生效。
2. **手机端规则编辑器**：可视化管理白名单正则、高危命令拦截规则与按项目覆盖策略。
3. **Tailscale 异地直连指引与连接测试**：支持在设置页保存多个地址（LAN IP + Tailscale IP），自动优先局域网、失败自动切 Tailscale。
4. **安全加固**：可选自签 TLS 证书与指纹锁定（Certificate Pinning）。
