# 产品需求文档（PRD）— Antigravity LAN Remote

## 1. 背景与痛点

Antigravity 官方自带的 Remote Control 依赖 Google 云端信令（`jetski-webchannel.googleapis.com`）与 WebRTC TURN 中继（`74.125.247.128:3478`）：
- 在中国大陆或复杂代理环境下，经常因代理节点限制、UDP/TURN 丢包或节点切换导致网页端卡在 `Connecting to instance...`；
- 为了迁就 Remote Control 往往需要限制整机代理节点；
- 手机端仅有网页版，缺少原生 iOS 体验，也无法在 **Apple Watch** 上抬腕看进度和一键点 `Approve`。

**产品目标**：打造一套**纯局域网直连（支持可选 Tailscale 私网）**的 **Mac Antigravity 插件 + iPhone App + Apple Watch App**，让开发者离开工位（倒水、开会、躺沙发）时，依然能用手机和手表丝滑掌控本机上的 Antigravity Agent。

---

## 2. 目标用户与使用场景

### 场景 A：抬腕秒批（Apple Watch 核心场景）
- 开发者在 Mac 上让 Agent 跑一个较长任务，起身去接水。
- Agent 准备执行 `./gradlew assembleDebug` 或 `git commit`，触发 `PreToolUse` Hook。
- Apple Watch 震动弹出审批卡片，显示工具名、命令摘要、风险等级。
- 开发者在手表上点 **`✅ Approve`**（或 **`❌ Deny`**），Mac 端 1 秒内继续执行，无需回电脑。

### 场景 B：随时看进度 & 异常告警（Watch + iPhone）
- Agent 正在后台跑构建/重构，手表表盘组件（Complication）或 App 首页显示当前活跃任务数与状态（Running / Waiting Approval / Idle）。
- 任务完成或报错终止时，手机与手表立刻收到本地推送通知与结果摘要。

### 场景 C：移动端远程追问 / 发起新任务（iPhone 核心场景 + Watch 语音补充）
- 看到 Agent 汇报完结果，在 iPhone 上查看 Markdown 回复和工具调用摘要，直接输入（或手表语音听写）下一句指令，发送到当前会话继续执行；或新建一个会话并指定项目开始新任务。

### 场景 D：低噪音智能过滤（避免手表被刷屏）
- 开发者不希望每次 `read_file`、`ls`、`git status` 都震动手表。
- 通过可配置的规则引擎：只读/白名单命令自动 `allow` 放行；写操作、构建、网络、删除/Git 推送等命中审批规则时才推送到手机/手表。

---

## 3. 功能范围与优先级

### P0（MVP 必做）
1. **Mac 插件（Sidecar + Hooks）**
   - 随 Antigravity 自动启动的局域网 HTTP + WebSocket Bridge 服务。
   - Bonjour（mDNS）局域网服务广播（`_agyremote._tcp`），iPhone 自动发现 Mac，也支持手动输入 IP/端口。
   - 扫码 / 6 位动态配对码配对，颁发设备专属 Bearer Token，支持在 Mac 端撤销设备。
   - **`PreToolUse` 远程审批闭环**：拦截匹配的工具调用 → 推送审批请求 → 接收 `allow` / `deny` / `ask`（回电脑审）→ 软超时自动回退 `ask`。
   - **审批过滤规则**：默认内置安全分层（只读工具直通、高危/写命令需审批），支持手机端查看与开关“静音模式/自动回退电脑模式”。
   - **`Stop` Hook 事件通知**：任务结束/异常时推送摘要。
   - **会话列表 & 实时 Transcript 同步**：读取本机活跃会话列表、运行状态与最新对话内容推送给客户端。
   - **向现有会话发消息 & 新建会话**：通过 Sidecar 内置 `agentapi send-message` 与 `agentapi new-conversation` 实现。

2. **iOS App（iPhone）**
   - 局域网自动发现 Mac + 扫码/配对码绑定。
   - 审批收件箱（Pending Approvals）：高优先级置顶展示，支持一键 `Approve` / `Deny` / `回电脑`、查看完整命令参数与工作目录。
   - 会话列表页：显示运行状态徽章（运行中 / 等审批 / 空闲）、最近更新时间、摘要。
   - 会话详情页：实时流式显示用户消息、Agent 最终回复与折叠的工具调用记录；底部输入框支持向当前会话发追问。
   - 新建任务入口：选择项目/默认环境并输入 prompt 发起新会话。
   - 连接状态指示器 + 断线自动重连 + 本地通知（支持在锁屏通知上直接长按点 Approve/Deny）。

3. **watchOS App（Apple Watch）**
   - 与 iPhone 共享配对凭证（通过 `WatchConnectivity` 自动同步，无需手表单独配对）。
   - **审批队列视图（首屏最高优先级）**：大按钮 `Approve`（绿）/ `Deny`（红）/ `Mac`（灰），显示命令精简摘要与倒计时进度条，附带清晰触觉反馈（Haptics）。
   - **活跃会话概览**：查看当前正在运行的任务名与最新一条状态。
   - **快捷回复 / 语音追问**：对当前活跃会话使用 watchOS 系统听写或预设短语（如“继续”、“修一下报错”、“停下来总结进度”）发消息。
   - **通知快捷操作**：手表收到审批通知时，可直接点通知下方 Action 按钮完成 Approve/Deny，甚至无需打开 App。

### P1（体验增强）
- **手机端审批规则可视化编辑**：自定义白名单正则（如 `^git (status|diff|log)` 自动放行）、黑名单正则（如 `rm -rf` 强制审批或直接拒绝）。
- **Apple Watch 表盘复杂功能（WidgetKit Complication）**：显示“运行中任务数 / 待审批角标”。
- **一键“离开模式 / 在桌模式”切换**：在电脑前工作时一键切回“桌面审批模式”（Hook 直接返回 `ask` 不打扰手表）；离开工位时切到“远程审批模式”。
- **多台 Mac 管理**：iPhone 支持绑定家里和公司的多台 Mac，自由切换。

### P2（进阶扩展）
- **MCP 远程问答工具（`ask_remote_user`）**：让 Agent 在需要做技术选型/方案确认时，把结构化选项推到手机和手表上点选，结果直接返回给 Agent。
- **Tailscale / 自定义域名支持**：外出脱离家里 Wi-Fi 时，通过 Tailscale 私网 IP 继续直连家里的 Mac。
- **LAN TLS（自签 CA 或局域网证书 Pinning）**：进一步加密局域网传输。

---

## 4. 非目标（明确不做）

- 不搭建任何公网中转服务器或云账号体系。
- 不复刻完整的 IDE 代码编辑器或 Diff 逐行编辑功能（手机/手表聚焦**监控、审批、轻对话**）。
- 不做越狱/私有 API/UI 自动化模拟点击桌面弹窗。

---

## 5. 安全与隐私要求

1. **绑定鉴权**：未配对设备仅能访问 `/api/v1/health` 与 `/api/v1/pair`；所有控制接口和 WebSocket 必须携带有效设备 Token。
2. **配对防暴力破解**：6 位配对码仅在用户主动触发“添加设备”后生效，有效期 120 秒，错误 5 次自动失效。
3. **Fail-Safe 原则**：
   - Hook 等待超时（如 150s）、Sidecar 未启动、或当前没有任何在线移动设备时，Hook **必须返回 `{"decision": "ask"}`**，交由 Mac 本地确认，绝不自动 `allow`。
4. **敏感信息脱敏**：推送到手表通知预览的命令参数默认截断并过滤明显密钥模式（如 `TOKEN=`、`API_KEY=`、`Bearer `），完整内容需打开 App 查看。
5. **最小监听面**：默认监听局域网网卡，提供设置项可限制仅允许私有网段（RFC1918 + `100.64.0.0/10` Tailscale 网段）访问。
