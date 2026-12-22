# Antigravity Remote (`antigravity-lan-remote`)

一款让你在 **iPhone** 上随时查看和控制 Mac 上 **Antigravity**、**Claude Code**、**OpenAI Codex**（桌面端 & CLI）与 **DeepSeek Harness (`dsh`)** 任务的远程客户端与桥接系统，支持 **局域网 HTTPS/WSS 证书指纹锁定直连** 与 **自建公网 VPS 加密反向隧道**。

> [!NOTE]
> 本项目在原版局域网远程控制基础上增加了 Claude Code、Codex 桌面端/CLI 与 DeepSeek Harness (`dsh`) 支持，以及自建 VPS 公网加密通道、局域网 TLS 自动指纹锁定、图文收发与全屏缩放、双引擎额度监控与会话内查询、高危审批安全放行、会话归档/删除、草稿持久化与 Bark 离线推送。

---

## 核心特性

- **多引擎统一管理**：按项目文件夹查看、置顶及搜索 **Antigravity**（Desktop + CLI）、**Claude Code**、**OpenAI Codex**（Desktop App + CLI）和 **DeepSeek Harness (`dsh`)** 的会话，自动过滤内部子会话。
- **Claude Code 远程控制**：从 iPhone 新建会话、选择模型、向会话追问或停止从手机启动的任务（REST API `POST /api/v1/conversations` 另支持 `permissionMode` 白名单）。安装 Claude Code 原生插件后，工具审批可通过已配对设备处理。
- **全链路加密通信**：
  - **局域网（LAN）**：支持 `AGY_REMOTE_TLS=1` 自动签发持久化 P-256 证书，iOS 端锁定 SHA-256 证书指纹（HTTPS/WSS），防公共 Wi-Fi 窃听与劫持；
  - **公网远程（可选）**：通过自有 VPS（Caddy 自动申请 HTTPS 证书 + 受限 SSH 反向隧道 + 隔离回环端口 `127.0.0.1:18766` + `X-Remote-Proxy-Secret` 校验）实现无域名、跨外网安全访问；通过 VPS HTTPS 认证后还可自动同步并锁定 Mac 的局域网证书指纹。
- **原生级移动端交互**：
  - 实时流式 Markdown 渲染、代码块一键复制、连续工具调用自动折叠；
  - 双向图片支持：手机相册上传图片给 AI、自动识别 AI 截屏与生成图（支持缩略图省流 + 点开无缝加载高清原图 + 原生双指缩放与保存）；
  - 模型与思考深度（`Low / Medium / High / XHigh`）分离选择，按会话持久化并在会话内提示切换；
  - 一键调用已安装的 **Skill（`/ Skill`）**：自动发现本机插件与自定义 Skill，置顶推荐 `/codex-swarm`、`/codex-collab`、`/grill-me` 等协作开发工作流，支持搜索与无损插入草稿；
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
