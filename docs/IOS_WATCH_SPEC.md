# iOS + watchOS 客户端技术与交互规范（IOS_WATCH_SPEC.md）

本文档指导接手 Agent 设计和实现原生 **iPhone（iOS）+ Apple Watch（watchOS）** 应用。

---

## 1. 技术栈与工程组织

- **语言与框架**：Swift 6 / SwiftUI（Declarative UI + `@Observable`）
- **最低系统版本**：**iOS 17.0+** / **watchOS 10.0+**（充分利用 SwiftUI `@Observable`、`TabView(.verticalPage)`、watchOS 10 Smart Stack / WidgetKit）
- **工程管理**：
  - `apple/Shared`：纯 **Swift Package**（零 UIKit/WatchKit 依赖，只依赖 `Foundation` / `Network` / `Security`），包含：
    - 协议 DTO（严格对齐 [`PROTOCOL.md`](./PROTOCOL.md)）
    - REST Client（`URLSession`）+ WebSocket Client（`URLSessionWebSocketTask` + 指数退避自动重连 + 心跳）
    - Keychain 凭证封装（配对的 `HostProfile` 与 `deviceToken`）
    - Bonjour 发现器封装（`NWBrowser` 扫描 `_agyremote._tcp`）
    - 审批状态与去重管理器（可 100% 在终端用 `swift test` 跑单测！）
  - `apple/project.yml`：使用 **XcodeGen** 定义 `iOSApp`、`WatchApp`、`WatchComplications` 三个 Target，避免维护易冲突的 `.xcodeproj`。

> [!NOTE]
> 本机当前有 `Swift 6.4.2`（Command Line Tools），尚未安装完整版 `Xcode.app`。实现时应先保证 `apple/Shared` 可通过 `swift test` 全绿，同时提供完整的 `project.yml` 与 SwiftUI 源码，待用户安装 Xcode 后一键 `xcodegen generate` 即可在真机/模拟器运行。

---

## 2. iPhone 与 Apple Watch 双通道通信策略（关键设计）

Apple Watch 在后台与省电策略下有特殊限制，因此必须采用 **“直连优先 + WatchConnectivity 兜底”** 的双通道架构：

### 2.1 凭证与配置同步（`WatchConnectivity`）
- 用户**只需在 iPhone 上配对一次 Mac**（扫码或 6 位码）。
- iPhone 配对成功后，通过 `WCSession.default.updateApplicationContext(...)` 自动把 `{ bridgeId, hostName, lanHost, port, deviceToken }` 推送到 Apple Watch（Watch 收到后写入本地 Keychain）。

### 2.2 手表前台直连局域网（低延迟最优路径）
- Apple Watch 连接到同一 Wi-Fi 时，App 打开到前台后直接通过 `URLSessionWebSocketTask` 连接 `ws://<mac-lan-ip>:<port>/ws`，审批点击通过 HTTP `POST /api/v1/approvals/:id/decision` 直达 Mac，延迟 **< 100ms**。
- **Watch 直连失败时的兜底**：若手表当前未直连 Wi-Fi（仅通过蓝牙连着 iPhone），自动降级走 `WCSession.default.sendMessage(...)` 把审批决策发给 iPhone，由 iPhone 代发给 Mac Sidecar！

### 2.3 锁屏 / 息屏时的抬腕通知与快捷审批（核心体验）
由于纯局域网场景不走公网 APNs，通知由 **iPhone 收到 WebSocket 事件后触发本地通知（`UNUserNotificationCenter`）**，系统会自动镜像转发到佩戴着的 Apple Watch：
- **注册自定义通知类别** `AGY_APPROVAL_CATEGORY`：
  - Action 1：`APPROVE_ACTION` — 标题 `"Approve"`（非破坏性，后台静默处理 `options: []`）
  - Action 2：`DENY_ACTION` — 标题 `"Deny"`（破坏性红色 `options: [.destructive]`）
  - Action 3：`DEFER_ACTION` — 标题 `"回电脑审"`（`options: []`）
- 当 iPhone 处于前台/后台保活连接（或打开 App）收到 `approval.requested` 时，立即调度本地通知（包含 `approvalId`、命令脱敏摘要）。
- iPhone 锁屏时，iOS 自动将该通知镜像到 Apple Watch，手表震动抬腕即可看到按钮，直接点 **Approve** 触发 `UNUserNotificationCenterDelegate.didReceive` 回调，在后台发 `POST /api/v1/approvals/:id/decision` 给 Mac！

> [!WARNING]
> **iOS 后台 WebSocket 限制说明（必须在文档和 UI 中坦诚告知）**：
> iOS 在 App 退入后台约 30 秒后会挂起普通 TCP/WebSocket 连接，这意味着**纯局域网无 APNs 模式下**：
> - 当 iPhone 前台亮屏或刚退后台时，通知实时可达；
> - 若 iPhone 长时间锁屏挂起，手表打开 Watch App 时会直接连 Mac 局域网拉取当前待审批队列并立即操作；
> - 后续如需 24 小时后台锁屏必达推送，可在 P2 阶段引入可选的轻量级自托管推送转发（如 Bark / ntfy / 个人 Apple Developer Push 证书）。

---

## 3. iPhone App 页面与交互规范

底部 `TabView` 保持极简 3 个 Tab：

1. **审批（Approvals）— 带未读红点角标**
   - 顶部状态栏：当前连接的 Mac 名称、绿色/红色连接点、**“离开模式（远程审批）/ 在桌模式（回电脑）”一键开关**。
   - **待审批卡片列表（Pending）**：
     - 展示：工具名图标（终端 / 写文件 / MCP）、所属会话名、风险徽章（低/中/高，高风险红框高亮）、等宽字体命令/路径预览、剩余倒计时进度条。
     - 可展开查看完整 JSON 参数与 `cwd`。
     - 底部三按钮：`Approve`（绿，主按钮）、`Deny`（红，支持长按或弹窗附带拒绝原因）、`Mac`（灰，转回电脑审）。
   - 下方折叠区：最近 20 条历史审批记录。

2. **会话（Conversations）**
   - 顶部 `+` 按钮：新建会话（输入 prompt，调用 `POST /api/v1/conversations`）。
   - 会话列表：展示标题、项目名、运行状态（动态呼吸点表示 `running`，橙色角标表示 `waiting_approval`）、最后更新时间。
   - **会话详情页**：
     - 实时流式展示消息气泡（支持基础 Markdown 渲染）和可折叠的工具调用胶囊（显示工具名与成功/失败状态）。
     - 顶部若该会话有待审批项，悬浮置顶审批横幅，不用切 Tab 就能直接点 `Approve`。
     - 底部输入框：支持向当前会话发送追问（调用 `POST /api/v1/conversations/:id/messages`）。

3. **设置（Settings）**
   - **Mac 设备管理**：Bonjour 自动扫描列表 + 扫码配对按钮 + 手动输入 IP/端口（兼容 Tailscale）。
   - **审批过滤规则**：开关“自动放行只读工具”、编辑白名单/高危命令正则。
   - **手表同步状态**：显示 Apple Watch 配对与凭证同步状态，提供“重新同步到手表”按钮。

---

## 4. Apple Watch App 页面与交互规范

专为**单手 3 秒操作**设计，避免小屏堆砌文字：

1. **首屏：待审批视图（有待审批时自动切入）**
   - 顶部：风险颜色标签 + 工具名（如 `RUN_COMMAND`）+ 倒计时秒数（如 `112s`）。
   - 中部：大号清晰等宽摘要（最多 4 行，支持 Digital Crown 滚动查看完整命令）。
   - 底部双大按钮（全宽，易点不误触）：
     - **`Approve`**（绿色圆角全宽按钮）
     - **`Deny`**（红色） + **`Mac`**（灰色小按钮）
   - 触觉反馈：
     - 收到新审批：`WKInterfaceDevice.current().play(.notification)`
     - 点击 Approve 成功：`.success`
     - 点击 Deny 成功：`.directionDown`
     - 网络失败或已过期：`.failure`

2. **次屏：活跃任务概览（TabView 垂直分页）**
   - 显示当前 Mac 连接状态与正在运行的会话卡片（标题 + 运行状态 + 最新一句话摘要）。
   - 点击任意会话进入快捷操作页：
     - **语音追问**：调用 watchOS 系统听写输入法发消息给该会话；
     - **快捷短语**：一键发送预设短语（`"继续"`、`"查看报错并修复"`、`"总结当前进度"`）。

3. **表盘复杂功能（WidgetKit Complication，P1）**
   - 支持 `accessoryCircular`、`accessoryCorner`、`accessoryRectangular`：
     - 显示状态图标 + 待审批数字或运行中任务数，点击直达 Watch App 审批页。

---

## 5. Info.plist 必需权限声明（局域网必配，缺一不可）

在 iOS 与 watchOS 的 `Info.plist` 中必须声明：
- `NSLocalNetworkUsageDescription`：说明应用需要访问本地网络以发现并连接同局域网 Mac 上的 Antigravity 服务。
- `NSBonjourServices`：`["_agyremote._tcp"]`。
- `NSAppTransportSecurity`：`NSAllowsLocalNetworking = true`（允许局域网内明文 HTTP/WS 通信，同时不影响公网 ATS 安全策略）。
- `NSCameraUsageDescription`（仅 iOS）：用于扫描 Mac 端展示的配对二维码。
