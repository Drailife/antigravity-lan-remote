# Antigravity LAN Remote

用 iPhone 或电脑上的 LAN Remote 面板查看 Agent 会话、发起任务、追问和处理审批。任务在你选择的电脑上运行，Mac 和 Windows 可以分别配对。局域网直连无需 VPS。

**第一次使用**请先在电脑上安装并登录想用的 Agent，再启动桥接、安装 iOS 客户端并扫码配对。只用 Codex 或 Antigravity 时可以跳过 Claude Code。

## 选用哪些功能

| Agent | 启动方式 | 使用前检查 |
| --- | --- | --- |
| Antigravity | 桌面、CLI | 桌面操作需要启用 Relay。CLI 和额度查询需要已登录的 `agy` |
| Codex | 桌面、独立 CLI | 桌面模式需要正在运行的 Codex 和支持 `--remote unix://` 的 CLI。独立模式需要可用的 `codex` |
| Claude Code | CLI | 安装并登录 `claude`。要把工具审批交给配对设备，还要安装原生插件 |
| DeepSeek Harness | CLI | 确认 `dsh` 可运行。自定义安装可指定 `DSH_BIN` |

每台电脑共用一个 Node.js Bridge。原生插件把审批和提问交给它，桌面 Relay 连接 Antigravity，独立任务由相应 CLI 执行。客户端通过 HTTP 获取快照和发出操作，通过 WebSocket 接收增量更新。开启 TLS 后，两条连接使用 HTTPS 和 WSS。

## 1. 在电脑上启动桥接

以下命令从仓库根目录执行。先选对应平台。已有服务运行时请直接进入配对步骤，避免重复启动。

### macOS

需要 Node.js 20 或更高版本，推荐 24。安装脚本使用 Python 3，配置 Codex 时建议用 Python 3.11 或更高版本。

首次使用建议先在前台启用 TLS，等待桥接生成本机证书。保留终端运行即可配对。

```sh
AGY_REMOTE_TLS=1 node plugin/sidecars/lan-bridge/src/index.mjs
```

需要插件面板、原生 Hooks 或由宿主拉起服务时，另开终端按需安装。

```sh
./scripts/install-native-plugins.sh --all --dry-run
./scripts/install-native-plugins.sh --antigravity
# 也可以单独选择 --codex、--claude 或用 --all 安装全部
```

安装器会备份并合并已有配置。重新打开所选宿主，启动一个会话以启动或复用桥接。Antigravity 中可打开 **LAN Remote Pairing & Status**。要卸载某一项，可执行 `./scripts/install-native-plugins.sh --claude --uninstall`，并按需替换宿主选项。

已有 TLS 身份时默认复用。未生成身份且未显式启用 TLS 时可能使用 HTTP，请仅在本机调试。已经运行的进程不会因另一个终端设置环境变量而切换协议。

### Windows

使用 Windows 原生 Node.js 24 和 PowerShell。把仓库放在长期保留的目录，计划任务和面板会引用这里的脚本。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1
Get-ScheduledTask -TaskName AntigravityLANRemoteBridge
```

这会安装桌面中继并启动登录时运行的 HTTPS 桥接。需要 Antigravity 桌面控制时，重新打开 Antigravity，确认 **LAN Remote Agent Relay** 已启用。只想前台调试桥接时可单独运行 `scripts\windows\start-bridge.ps1`，不要同时启动计划任务。

要在 Antigravity 侧栏使用面板，再执行下面的命令并重新打开宿主。

```powershell
node .\scripts\windows\install-panel.mjs
```

面板只转发到本机桥接。安装器会备份有变化的配置，遇到已有的手动安装目录会停止并保留原文件。此时可继续用已有面板或本机浏览器。卸载计划任务可为 `install-tasks.ps1` 添加 `-Uninstall`，已启动的子进程可能仍在运行。

## 2. 安装 iPhone 客户端并配对

构建需要 Mac、Xcode 16 或更高版本、Swift 6 和 XcodeGen，手机需运行 iOS 17 或更高版本。Windows 用户也可以用 Mac 构建的同一个客户端。当前工程生成 iOS App，仓库中的 Watch 源码没有独立构建目标。

```sh
cp -n apple/Local.xcconfig.example apple/Local.xcconfig
# 填写自己的 DEVELOPMENT_TEAM 和唯一的 PRODUCT_BUNDLE_IDENTIFIER
cd apple
xcodegen generate
open AntigravityLANRemote.xcodeproj
```

在 Xcode 中选择 **AntigravityRemoteiOS** 和你的 iPhone，确认签名团队、Bundle ID 后运行。也可以在 `apple/` 目录用本地签名配置构建，然后用 Xcode 的设备窗口安装产出的 App。

```sh
xcodebuild -project AntigravityLANRemote.xcodeproj \
  -scheme AntigravityRemoteiOS -configuration Release \
  -destination 'generic/platform=iOS' -xcconfig Local.xcconfig \
  -derivedDataPath /tmp/lan-remote-build build
```

1. 电脑和手机接入同一可信局域网。电脑打开插件面板或 [本机 HTTPS 管理页](https://127.0.0.1:18765/)，点击 **添加设备**。自签名证书可能触发浏览器提示，请先核实地址和证书。
2. 在 iPhone 打开 **设置 → 添加 / 配对电脑**，允许本地网络和相机权限，扫描二维码。手动配对时按提示填写电脑的局域网地址和六位配对码。手机上的 `127.0.0.1` 指向手机自己。
3. 确认能看到这台电脑的会话。为第二台电脑重复扫码，再到设置切换主机。TLS 配对二维码携带证书指纹。设备丢失时请从电脑管理页撤销配对。

## 3. 日常操作

- **筛选会话**。手机设置中的「Agent 管理」按电脑保存可见引擎、默认引擎和启动方式。隐藏会保留历史，也不会改变服务权限。插件会话列表可以按项目分组或按时间浏览，支持搜索和折叠项目。
- **新建任务**。先选 Agent 和桌面或 CLI 模式，再选工作目录、模型和可用的推理强度。只有支持的组合才会显示 Fast。首次建议发送「请只回复当前工作目录」，核对返回路径后再安排文件操作。
- **继续任务**。Codex 桌面运行时，直接发送可「立即引导」。识别到当前轮次后，可点「停止」中断，或输入新指令后点「停止并接管」并确认。手机会在确认中断且会话空闲后沿用原会话发送。接管不会撤销已完成的操作，也不会阻止桌面继续使用该会话。缺少入口时请核对手机和桥接版本，等待桌面同步当前轮次。桥接启动的独立任务如显示「停止后继续」，确认后最多等待旧进程退出 5 秒。超时或会话仍忙时不会自动补发。Antigravity 桌面请求停止后，请等状态恢复空闲再发送。没有消息队列。
- **把新会话放到 Codex 桌面项目**。在手机「新建会话」选择 Codex 和「桌面端」，点「选择桌面项目」搜索项目或根目录。也可以直接选工作文件夹，手机会显示匹配的项目。子目录保留为实际工作目录。多个项目共用一个目录时，请在「归入项目」中指定一个。
- **使用其他目录**。选择「仅使用文件夹」时会话放在「最近」。没有匹配项目时，也可以选「新建桌面项目」，发起后按文件夹名称创建。需要支持项目接口的 Codex 桌面服务。历史会话不会移动。
- **桌面独占的 Codex 会话**。在手机聊天页右上角点分支图标，选「连接原会话」尝试恢复原线程。若提示 `already has an active writer`，可等桌面释放后再连，或确认「分支续聊」。分支使用新 ID，沿用 Codex 已保存的上下文，复制手机草稿但不自动发送。原任务继续运行，请避免两边同时改相同文件。部分分支只显示新消息，完整历史仍在原会话。此功能依赖本机 Codex 服务支持 `thread/fork`。
- **编辑与阅读**。手机支持图片附件、截取当前 App 画面、插入当前引擎的技能、复制或引用局部文字、横向滚动表格和浏览项目文件。发送截图前先检查预览。插件回复草稿按会话保留在当前页面内存中，刷新页面会丢失。
- **额度与服务状态**。Antigravity 和 Codex 的剩余额度分别展示，单项失败可单独排查。DeepSeek 尚未接入额度。服务检测仅供参考，WebSocket 重连时仍可尝试 HTTP 发送。未收到明确结果时，先看会话里是否已有该消息，避免重复提交。
- **审批与通知**。在审批列表核对工具、参数和工作目录，再决定是否允许。桥接不可用时审批回退到宿主询问。需要离线通知时，在设置中启用 Bark、粘贴个人推送地址并发送测试通知。请妥善保管带密钥的地址。

## 远程访问与数据保护

默认数据目录为 `~/.gemini/antigravity/sidecar_data/antigravity-lan-remote/lan-bridge/data`，Windows 下的 `~` 指当前用户目录。升级前备份该目录，保留配对记录、`tls-identity.json` 和远程配置。请勿把密钥、配对二维码、运行时文件或本地签名配置提交到 Git。

仅向可信局域网开放桥接端口 18765。请勿将 18765、远程代理入口 18766 或桌面 Relay 18767 直接映射到公网。外出访问时先完成局域网配对，再按 [VPS 部署说明](docs/VPS_REMOTE_SPEC.md) 配置 HTTPS 反向代理和受限 SSH 反向隧道。

- 在数据目录配置 `remote-proxy.json`，使用回环地址、独立随机密钥和实际 HTTPS 公网地址。限制文件权限。
- VPS 代理仅转发允许的 API 和 WebSocket，注入 `X-Remote-Proxy-Secret` 并阻止配对、本地管理和 UI 路由。每台电脑使用独立密钥、代理入口和隧道端口。
- 在手机对应电脑的网络设置中填写公网地址和端口，测试成功再保存。Windows 隧道参数示例见 [计划任务脚本](scripts/windows/install-tasks.ps1)。

### Windows 隧道自动重连

新装的 VPS 隧道在用户登录后启动。Windows 每分钟尝试启动一次，已有实例运行时跳过。SSH 正常退出也能恢复。断网后需等 SSH 心跳判定掉线，电脑休眠、关机或用户注销期间无法远程连接。

已有隧道可在原 Windows 用户下运行以下命令，保留 VPS 地址、端口和密钥，单独升级隧道任务。无需重装桥接或重新配对。

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\install-tasks.ps1 -EnableTunnelReconnect
Get-ScheduledTaskInfo -TaskName AntigravityLANRemoteTunnel
```

检查下一次运行时间是否已安排。如需手动停用，请先禁用计划任务再停止它，单独停止会触发下一轮重连。

## 排查问题和升级

| 现象 | 建议检查 |
| --- | --- |
| 电脑管理页打不开 | 核对服务是否运行、TLS 与 URL 是否一致。仅本机调试 HTTP 时用 `http://127.0.0.1:18765/` |
| 手机连不上 | 核对当前主机、Wi-Fi 隔离、防火墙、本地网络权限以及证书指纹。不要通过删除配对目录来排错 |
| Codex 桌面显示可用但没有回复 | 端点存在只代表发现了服务。检查桌面登录、原生 CLI、网络和代理。Windows 计划任务与 WSL 的环境可能不同。桌面失败不会静默切到独立 CLI |
| Codex 桌面项目归属不符 | 核对手机所选电脑、桌面模式和「归入项目」。若列表读取失败，请检查桌面服务及桥接版本。若发送超时，先刷新桌面列表和「最近」，避免重复创建 |
| 模型或额度为空 | 用启动桥接的用户核对 CLI 登录和路径。Antigravity 可先运行 `agy usage --json`，必要时指定 `AGY_REMOTE_AGY_BIN`。Windows 自定义安装的 DeepSeek 可先启动 Harness 再启动桥接 |
| 更新后仍是旧版本 | 确认实际运行目录与仓库版本。先检查活动任务，空闲后再更新部署并重启。Windows 可重新运行 `install-relay.ps1` 更新中继，停止计划任务后核实旧监听 PID，避免误停其他 Node 进程 |

## 开发与验证

桥接使用 Node 内置模块，无需安装 npm 运行时依赖。以下命令从仓库根目录运行。

```sh
(cd plugin/sidecars/lan-bridge && npm test)
(cd apple/Shared && swift test)
agy plugin validate ./plugin
```

自动化测试包含模拟的 Agent 和临时配置。合并或发布前，建议在实际使用的系统上依次检查扫码、切换主机、新建、追问、停止、审批与断线恢复。验证模型调用时以收到真实回复和恢复空闲为准。

- [架构](docs/ARCHITECTURE.md) · [HTTP 与 WebSocket 协议](docs/PROTOCOL.md) · [Hooks 转发](docs/HOOK_PASSTHROUGH_SPEC.md)
- [Codex 接入](docs/CODEX_INTEGRATION_SPEC.md) · [Claude Code 与原生插件](docs/CLAUDE_AND_NATIVE_PLUGINS_SPEC.md) · [VPS 远程访问](docs/VPS_REMOTE_SPEC.md)
- [桥接和面板源码](plugin/sidecars/lan-bridge/src/) · [iOS 界面](apple/iOSApp/) · [Swift 共享层](apple/Shared/)
