# Antigravity Remote (`antigravity-lan-remote`)

一款让你在 **iPhone** 上随时查看和控制 Mac 上 **Antigravity**、**Claude Code**、**OpenAI Codex**（桌面端 & CLI）与 **DeepSeek Harness (`dsh`)** 任务的远程客户端与桥接系统，支持 **局域网 HTTPS/WSS 证书指纹锁定直连** 与 **自建公网 VPS 加密反向隧道**。

> [!NOTE]
> 本项目在原版局域网远程控制基础上增加了 Claude Code、Codex 桌面端/CLI 与 DeepSeek Harness (`dsh`) 支持，以及自建 VPS 公网加密通道、局域网 TLS 自动指纹锁定、图文收发与全屏缩放、双引擎额度监控与会话内查询、高危审批安全放行、会话归档/删除、草稿持久化与 Bark 离线推送。

---

## 核心特性

- **多引擎统一管理**：按项目文件夹查看、置顶及搜索 **Antigravity**（Desktop + CLI）、**Claude Code**、**OpenAI Codex**（Desktop App + CLI）和 **DeepSeek Harness (`dsh`)** 的会话，自动过滤内部子会话。
- **Claude Code 远程控制**：从 iPhone 新建会话、选择模型、向会话追问或停止从手机启动的任务（REST API `POST /api/v1/conversations` 另支持 `permissionMode` 白名单）。安装 Claude Code 原生插件后，工具审批可通过已配对设备处理。
- **按设备管理 Agent**：在设置中分别配置每台电脑的可见引擎、默认引擎和启动方式，隐藏时保留历史。支持按桌面项目分组，「最近」和「其他会话」排在普通项目之前。
- **全链路加密通信**：
  - **局域网（LAN）**：支持 `AGY_REMOTE_TLS=1` 自动签发持久化 P-256 证书，iOS 端锁定 SHA-256 证书指纹（HTTPS/WSS），防公共 Wi-Fi 窃听与劫持；
  - **公网远程（可选）**：通过自有 VPS（Caddy 自动申请 HTTPS 证书 + 受限 SSH 反向隧道 + 隔离回环端口 `127.0.0.1:18766` + `X-Remote-Proxy-Secret` 校验）实现无域名、跨外网安全访问；通过 VPS HTTPS 认证后还可自动同步并锁定 Mac 的局域网证书指纹。
- **原生级移动端交互**：
  - 实时流式 Markdown 渲染，聊天表格支持按列对齐、单元格换行和横向滑动，每页最多 20 行。支持代码块一键复制和连续工具调用自动折叠。
  - 双向图片支持：手机相册上传图片给 AI、自动识别 AI 截屏与生成图（支持缩略图省流 + 点开无缝加载高清原图 + 原生双指缩放与保存）；
  - 模型与思考深度（`Low / Medium / High / XHigh`）分离选择，按会话持久化并在会话内提示切换；
  - **技能菜单**按当前引擎加载本机技能，支持搜索、刷新和插入草稿。Codex 使用 `$名称`，Antigravity 和 DeepSeek 使用 `/名称`。切换新会话的引擎时清除菜单插入的旧技能前缀，保留正文。
  - 未发送文字与图片草稿按会话自动持久化、支持待发图片全屏预览与删除。
- **双引擎额度监控与告警**：Antigravity（Gemini / Claude & GPT）与 Codex Pro 额度严格拆分展示；支持在会话输入框上方一键开关 **「额度查询」** 卡片，以及低额度/用尽自动横幅提醒。
- **项目文件远程查看（严格省流限额）**：支持在手机端直接浏览任意项目目录、查看源码/Markdown/日志与图片，**硬性限制纯文本文件 ≤ 5 MB（自动 gzip 压缩）、图片 ≤ 10 MB（优先加载缩略图，可按需看原图）**，自动跳过 `node_modules`/`.git` 并屏蔽 `.env`/`*.pem`/`*.key` 等敏感凭证文件。
- **精细化审批与离线推送**：支持「安全自动放行（仅拦截高危命令与跨工作区写入）」、自定义正则规则、以及 **Bark** 离线系统推送（待审批 / 任务完成 / AI 提问 / 异常中断）。

---

## 系统架构

Antigravity、Claude Code 和 Codex 是三个彼此独立的原生插件，共享一个单实例 `lan-bridge` 守护进程。启动任一已安装插件的宿主会话即可启动或复用该进程。DeepSeek Harness 由同一桥接服务通过 `dsh` CLI 和会话日志接入。设备在同一台 Mac 上配对一次即可访问各引擎。

```text
iPhone ── LAN HTTPS/WSS ──────────────┐
       └─ VPS + SSH 反向隧道（可选）──┤
                                     ▼
                            lan-bridge（单实例）◀── Antigravity 原生插件
                                     ▲         ◀── Claude Code 原生插件
                                     │         ◀── Codex 原生插件
                                     └──────────── DeepSeek Harness（CLI 和会话日志）
```

---

## 快速开始

### 1. 环境准备

- **Mac**：macOS 14+、Node.js 20+、Python 3.9+（运行 `scripts/install-native-plugins.sh` 安装 `--codex` 或默认 `--all` 需 Python 3.11+ 以校验 TOML），以及要使用的宿主（Antigravity、Claude Code CLI 或 Codex CLI）。自行编译 iOS App 还需 Xcode 16+ 和 [`xcodegen`](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）。
- **iPhone**：iOS 17+（开启「开发者模式」）。

### 2. 运行自动化测试（验证环境）

```bash
# Mac 端桥接、Hooks 与 MCP 测试（零外部 npm 依赖）
./plugin/hooks/run-node.sh --test ./plugin/sidecars/lan-bridge/test/*.test.mjs

# Apple Shared SwiftPM 单元测试（Swift 6）
(cd apple/Shared && swift test)
```

### 3. 安装并启动 Mac 端服务

在仓库根目录运行安装脚本。省略宿主选项时默认安装全部三个插件。

```bash
# 预览全部插件的安装操作
./scripts/install-native-plugins.sh --all --dry-run

# 安装全部插件
./scripts/install-native-plugins.sh --all

# 仅安装 Claude Code 插件
./scripts/install-native-plugins.sh --claude

# 仅卸载 Claude Code 插件
./scripts/install-native-plugins.sh --claude --uninstall
```

使用 `--antigravity` 或 `--codex` 可选装对应插件，使用 `--home <dir>` 可在指定的家目录中测试安装。安装脚本修改已有配置前会创建带时间戳的备份。安装后重新启动所选宿主并打开一个会话，即可启动或复用 `lan-bridge`。

**推荐开启局域网 HTTPS/WSS 加密（防公共 Wi-Fi 明文风险）**：
在启动 `lan-bridge` 时设置环境变量 `AGY_REMOTE_TLS=1`（或在你的 `LaunchAgent` plist 中加入 `<key>AGY_REMOTE_TLS</key><string>1</string>`），桥接服务会自动生成并持久化 `tls-identity.json`，并在配对二维码中携带 SHA-256 证书指纹。

启动后，通过浏览器访问 `https://127.0.0.1:18765` 或 `http://127.0.0.1:18765`，点击 **添加设备** 即可显示配对二维码与 6 位动态配对码。也可以在 Antigravity 右侧打开 **LAN Remote** 面板。

### 4. 编译并安装 iOS App

1. 复制签名模板并填入你自己的 Apple Team ID 与 Bundle ID（`apple/Local.xcconfig` 已加入 `.gitignore`，不会提交到 Git）：

   ```bash
   cp apple/Local.xcconfig.example apple/Local.xcconfig
   # 编辑 apple/Local.xcconfig，填入 DEVELOPMENT_TEAM 和 PRODUCT_BUNDLE_IDENTIFIER
   ```

2. 生成 Xcode 工程并运行：

   ```bash
   cd apple
   xcodegen generate
   open AntigravityLANRemote.xcodeproj
   ```

   在 Xcode 中选中 `AntigravityRemoteiOS` Target → `Signing & Capabilities` 选择你的开发团队后，即可直接运行到你的 iPhone；也可以使用命令行指定 `Local.xcconfig` 编译安装：

   ```bash
   xcodebuild -project AntigravityLANRemote.xcodeproj \
     -scheme AntigravityRemoteiOS \
     -xcconfig Local.xcconfig \
     -destination "id=<你的iPhone_UDID>" \
     -allowProvisioningUpdates build
   ```

3. 打开 iPhone 上的 **Antigravity Remote** → **设置 → 添加 / 配对 Mac**，扫描 Mac 端二维码完成绑定。

---

## 可选进阶配置

### 1. 配置公网 VPS 远程访问（外出随时可控）

如果你有一台公网 Linux VPS（假设公网 IP 为 `203.0.113.10`，开放 `443` 端口），可以按最小权限搭建纯加密通道（详细设计见 [`docs/VPS_REMOTE_SPEC.md`](./docs/VPS_REMOTE_SPEC.md)）：

1. **Mac 端创建隔离远程配置** `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data/remote-proxy.json`（权限 `0600`）：

   ```json
   {
     "enabled": true,
     "host": "127.0.0.1",
     "port": 18766,
     "secret": "<替换为随机生成的64位十六进制密钥>",
     "publicOrigin": "https://203.0.113.10"
   }
   ```

2. **VPS 端配置受限隧道账号与 Caddy HTTPS 反代**：
   - 创建专用无 Shell 账号 `agy-tunnel`，在 `authorized_keys` 中限制 `restrict,port-forwarding,permitlisten="127.0.0.1:18766"`；
   - Caddy 反向代理 `/api/v1/*` 与 `/ws` 到 `127.0.0.1:18766`，注入 `X-Remote-Proxy-Secret`，同时拦截 `/api/v1/local/*`、`/api/v1/pair`、`/ui/*` 返回 `403`；
   - VPS 的 SSH 建议锁定 `PermitRootLogin no` 与 `PasswordAuthentication no`。
3. **Mac 端建立持久化 SSH 反向隧道**：

   ```bash
   ssh -N -T -o StrictHostKeyChecking=yes -o ExitOnForwardFailure=yes \
     -i ~/.ssh/agy_remote_tunnel_ed25519 \
     -R 127.0.0.1:18766:127.0.0.1:18766 \
     agy-tunnel@203.0.113.10
   ```

4. **iPhone 端填写公网地址**：进入 **设置 → 点击 Mac 右侧网络图标 → 网络与远程设置**，填入 `203.0.113.10` 和端口 `443`，测试通过后保存。

### 2. 配置 Bark 离线推送

1. 在 iPhone App Store 搜索下载 **「Bark - 给你的手机发推送」**（开发者：`Finb`）并允许通知；
2. 复制 Bark 首页显示的专属地址（如 `https://api.day.app/<your-key>/`）；
3. 在 **Antigravity Remote → 设置 → Bark 离线推送** 中启用并粘贴链接，点击「测试推送」验证即可。

### 3. Windows 部署与 Mac + Windows 双机同时在线

桥接层（`lan-bridge`）与三引擎适配（Antigravity / Codex / DeepSeek Harness）均已兼容 Windows（Node.js 22/24+）：

Windows 桥接优先使用 npm 包内原生 `codex.exe` 和 Node 内置只读 SQLite。桌面中继支持直接调用 `language_server.exe agentapi`。额度功能需要另行安装并登录 [Antigravity CLI](https://antigravity.google/docs/getting-started/?app=antigravity&tab=cli)，确认 `agy usage --json` 可用。若计划任务看不到 CLI，可将用户环境变量 `AGY_REMOTE_AGY_BIN` 指向 `agy.exe` 的绝对路径，然后重启桥接。

更新已有部署时，先确认没有正在执行的任务，在仓库根目录运行 `git pull --ff-only`，重新执行 `scripts/windows/install-relay.ps1` 并重启 Antigravity 桌面端。停止再启动计划任务 `AntigravityLANRemoteBridge`，无需重新配对或重装隧道。

1. **在 Windows 上启动桥接服务（默认开启局域网 HTTPS/TLS）**：

   ```powershell
   # 前台测试运行
   powershell -ExecutionPolicy Bypass -File .\scripts\windows\start-bridge.ps1

   # 注册 Windows 任务计划程序，开机静默后台常驻
   powershell -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1
   ```

2. **在 iPhone 上同时绑定两台电脑**：
   - 打开 Windows 浏览器访问 `https://127.0.0.1:18765` → 点击 **添加设备**；
   - 在 iPhone App 的 **设置 → 添加 / 配对 Mac（或 PC）** 扫码绑定；之后可在设置页一键切换控制 Mac 或 Windows。
3. **Mac + Windows 共用同一台公网 VPS（零冲突）**：
   - 在 VPS 上为第二台电脑单独开一个 HTTPS 端口（例如 `8443`）并反代至独立回环端口（例如 `127.0.0.1:18767`）+ 独立 SSH 隧道密钥与 `X-Remote-Proxy-Secret`；
   - 在 Windows 上使用 `install-tasks.ps1 -VpsHost 203.0.113.10 -SshKeyPath "$env:USERPROFILE\.ssh\agy_remote_win_ed25519" -VpsTunnelPort 18767` 注册常驻隧道，iPhone 端对应主机填写端口 `8443` 即可与 Mac 同时在线互不干扰。

---

## 安全说明

- **设备凭证**：配对生成 256-bit 随机 `deviceToken` 存入 iOS Keychain；Mac 端仅存 SHA-256 哈希并以恒定时间校验。
- **公网隔离**：公网入口（`127.0.0.1:18766`）强制禁用设备配对、禁用本地管理页，并要求每个请求（含 `/api/v1/health`）同时通过代理密钥与设备 Token 校验。
- **公共 Wi-Fi 防护**：开启 Mac 端 `AGY_REMOTE_TLS=1` 后，局域网流量强制走证书指纹锁定 HTTPS/WSS；若在未启用 LAN TLS 的环境下连接陌生公共 Wi-Fi，建议在 App 中将连接策略切换为 **「仅远程 VPS」**。

---

## 常见问题与已知限制

- **手机新建「Codex 桌面端」会话时，为什么 Mac Codex 桌面端侧边栏会把它放到另一个文件夹下？**
  - 这是官方 `codex exec --remote unix://` 的接口限制：在 `--remote` 模式下，Codex CLI 不允许传入 `-C <工作目录>` 参数，因此 Mac 端 Codex Desktop 会把远程新建的会话默认归类到桌面端最近活跃的项目目录下。
  - **实际执行与手机端分组均正确**：桥接层会在首条提示词中附加 `[工作目录: <所选路径>]` 引导 Codex 在你选择的文件夹内实际读写文件，且手机端列表会自动解析该路径并归到对应文件夹下。
  - 如果你希望底层工作目录严格绑定且不依赖桌面端侧边栏，新建会话时选择 **「Codex (CLI)」** 模式即可（原生支持 `-C`）。
- **手机给 Antigravity 发送图片时，为什么 Mac 桌面端用户气泡显示的是本地路径？**
  - 官方公开的 `agentapi send-message` 命令行目前仅接受纯文本参数，暂无图片附件参数；因此手机上传图片后会先保存到 Mac 本地目录并附带路径提示供 AI 通过 `read_file` 查看。手机端会自动将其渲染为图片卡片，不影响 AI 识图。

---

## 文档索引

| 文档 | 说明 |
| :--- | :--- |
| [`AGENTS.md`](./AGENTS.md) | 架构约定、开发规范与验收要求 |
| [`docs/PRD.md`](./docs/PRD.md) | 产品需求、使用场景与过滤策略 |
| [`docs/ARCHITECTURE.md`](./docs/ARCHITECTURE.md) | Mac 插件 / Sidecar / Hooks / `agentapi` / MCP 架构 |
| [`docs/PROTOCOL.md`](./docs/PROTOCOL.md) | REST API、WebSocket 事件与审批状态机协议 |
| [`docs/CLAUDE_AND_NATIVE_PLUGINS_SPEC.md`](./docs/CLAUDE_AND_NATIVE_PLUGINS_SPEC.md) | Claude Code、Codex 原生插件与共享桥接进程规范 |
| [`docs/VPS_REMOTE_SPEC.md`](./docs/VPS_REMOTE_SPEC.md) | 公网 VPS 反向隧道隔离端口与安全规范 |
| [`docs/IOS_WATCH_SPEC.md`](./docs/IOS_WATCH_SPEC.md) | iOS / watchOS 客户端设计与交互规范 |

## 仓库目录结构

```text
antigravity-lan-remote/
├── README.md
├── docs/                            # 架构、协议、VPS 远程与移动端设计文档
├── scripts/                         # install-native-plugins.sh 等安装/卸载脚本
├── plugin/                          # Antigravity 插件本体（Sidecar + Hooks + MCP）
│   ├── hooks/                       # pre-tool-use / post-tool-use / stop
│   └── sidecars/lan-bridge/          # 单实例 Node 桥接服务
├── plugins/
│   ├── claude-code/                 # Claude Code 原生插件
│   └── codex/                       # Codex 原生插件
└── apple/                           # iOS + watchOS 工程（SwiftUI + SwiftPM / XcodeGen）
    ├── project.yml                  # 通用 XcodeGen 工程描述（不含个人签名）
    ├── Local.xcconfig.example       # 本地签名配置模板（复制为 Local.xcconfig 使用）
    ├── Shared/                      # 跨端协议、TLS 证书锁定、状态机与单元测试
    ├── iOSApp/                      # iPhone 客户端与自定义 App Icon
    └── WatchApp/                    # Apple Watch 客户端与 WidgetKit 组件
```

### 复制消息中的部分文字

长按聊天气泡，点「选择文本」，在打开的全文中双击或长按文字，拖动选区两端，再点「复制选中内容」或「引用选中内容」。选择页保留 Markdown 原文，方便跨段落选择和复制代码。折叠的长消息无需先展开。整条复制仍可直接用「复制全文」。

### 在 iPhone 会话中插入截图

「截取本屏」将当前 App 画面直接加入草稿，不保存到相册。要添加已有截图，请点输入框左侧的图片按钮，选择「插入手机截图」。每条消息最多附带 4 张图片，可预览或移除，点击发送时才上传。

「Mac 截屏」只在输入框填入请求 Mac 截屏的提示词。

### 运行中调整任务

Codex 桌面会话可用「立即引导」补充当前轮次的要求，沿用当前模型和强度。桥接启动的独立 CLI 任务可用「停止后继续」，发送前需要确认。桥接最多等待旧进程退出 5 秒，超时后保留手机草稿，不会自动重发。

Antigravity 桌面任务运行时可以编辑草稿，任务结束后请手动发送。所有会话均不再缓存待发消息。

### 在手机上停止 Antigravity

运行中或等待审批时，在聊天顶部点「停止」终止当前桥接启动的 CLI 进程。桌面任务点「请求停止」并确认，会向对应会话发送停止指令，同时拒绝该会话的待审批工具并暂时阻止新工具调用。已启动的操作可能继续运行。若 60 秒内未收到空闲确认，界面恢复当前任务状态。
