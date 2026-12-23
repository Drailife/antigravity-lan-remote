# WEB_UI_REDESIGN_SPEC.md — Gemini-Authored Architecture & Design System Specification

> **STRICT EXECUTION RULE FOR ALL CODEX SWARM WORKERS (`gpt-6.2-sol`, `reasoning_effort: low`)**:
> - Every layout decision, color token, typography rule, DOM structure, component interaction, and fallback strategy in this document is **final and owned by Coordinator (Antigravity / Gemini)**.
> - **DO NOT** invent alternative layouts, change colors/typography/spacing tokens, add decorative gradients/glows, or improvise workarounds.
> - **IF ANYTHING IS AMBIGUOUS, CONTRADICTORY, OR BLOCKED**: STOP immediately and report `@coordinator [blocked] <exact question>` on the board. Never silently invent a design or API change on your own.

---

## 1. File Ownership Boundaries (Zero Overlap)

### Global READ-ONLY (DO NOT MODIFY)
- `plugin/sidecars/lan-bridge/src/server.mjs`
- `plugin/sidecars/lan-bridge/src/ui/qr.js`
- `plugin/sidecars/lan-bridge/src/*.mjs` (all backend bridge modules)
- `docs/WEB_UI_REDESIGN_SPEC.md`
- `apple/**`, `plugins/**`, `scripts/**`

### Worker 1: `ui_markup_css_author`
Owns:
- `plugin/sidecars/lan-bridge/src/ui/index.html`
- `plugin/sidecars/lan-bridge/src/ui/styles/tokens.css`
- `plugin/sidecars/lan-bridge/src/ui/styles/components.css`
- `plugin/sidecars/lan-bridge/src/ui/styles.css`

### Worker 2: `ui_data_views_author`
Owns:
- `plugin/sidecars/lan-bridge/src/ui/js/api.js`
- `plugin/sidecars/lan-bridge/src/ui/js/views.js`

### Worker 3: `ui_app_tests_author`
Owns:
- `plugin/sidecars/lan-bridge/src/ui/app.js`
- `plugin/sidecars/lan-bridge/test/web-ui.test.mjs`

---

## 2. Visual Identity & Design System (`styles/tokens.css`)

**Aesthetic**: **Tactile Graphite & Paper** — Precision Mission Control (inspired by native macOS / Linear / Raycast craftsmanship). Clean architectural surfaces, crisp hairline borders, high-contrast typography, subtle elevation, zero gimmicky neon gradients or visual clutter.

### 2.1 Cascade Layers (Mandatory First Line of `styles.css` and `tokens.css`)
```css
@layer reset, tokens, base, layout, components, utilities;
```
- **NEVER** use a global `*` reset. Reset only specific elements inside `@layer reset` (`html, body, h1, h2, h3, p, ul, ol, pre, figure, dialog`).

### 2.2 Color Scheme & Exact Design Tokens (`styles/tokens.css`)
- HTML `<head>` MUST include `<meta name="color-scheme" content="light dark" />`.
- `:root` MUST set `color-scheme: light dark;`.
- Define raw light/dark pairs AND semantic tokens using `@media (prefers-color-scheme: dark)` fallback PLUS `@supports (color: light-dark(white, black))` `light-dark(...)` pairs:

| Semantic Token | Light Value | Dark Value | Purpose |
| :--- | :--- | :--- | :--- |
| `--bg-canvas` | `#f5f6f8` | `#0c0e12` | Page background |
| `--bg-rail` | `#eceef2` | `#101319` | Left navigation rail |
| `--bg-surface` | `#ffffff` | `#151922` | Primary cards & panels |
| `--bg-elevated` | `#f8f9fb` | `#1c212d` | Nested rows, inputs, chips |
| `--bg-code` | `#f1f3f7` | `#0a0d12` | Command/code blocks |
| `--border-subtle` | `rgba(15, 23, 42, 0.09)` | `rgba(255, 255, 255, 0.08)` | Hairline borders |
| `--border-strong` | `#7b8794` | `#637083` | Interactive & input borders (guaranteed >= 3.2:1 WCAG 1.4.11) |
| `--text-primary` | `#0f172a` | `#f1f5f9` | Headings & primary copy (≥7:1) |
| `--text-secondary` | `#475569` | `#94a3b8` | Secondary labels (≥4.5:1) |
| `--text-muted` | `#64748b` | `#7c8aa0` | Metadata & timestamps |
| `--accent` | `#4f46e5` | `#818cf8` | Primary brand accent (Indigo) |
| `--accent-ink` | `#ffffff` | `#0b1024` | Text on `--accent` |
| `--ok` | `#15803d` | `#22c55e` | Connected / Remote / Approve |
| `--ok-ink` | `#ffffff` | `#052e16` | Text on `--ok` |
| `--warn` | `#b45309` | `#f59e0b` | Connecting / Medium risk / Waiting |
| `--danger` | `#dc2626` | `#f87171` | High risk / Deny / Error |
| `--danger-ink` | `#ffffff` | `#2a0a0a` | Text on `--danger` |
| `--provider-agy` | `#4f46e5` | `#818cf8` | Antigravity engine badge |
| `--provider-codex` | `#0f766e` | `#2dd4bf` | Codex engine badge |
| `--provider-claude` | `#c2410c` | `#fb923c` | Claude Code engine badge |
| `--provider-deepseek` | `#0369a1` | `#38bdf8` | DeepSeek engine badge |
| `--focus-ring` | `#4f46e5` | `#a5b4fc` | `:focus-visible` 2px solid outline |

- **Soft tint surfaces**: Use `color-mix(in oklab, var(--ok) 14%, transparent)` (ALWAYS `in oklab`, NEVER `in oklch`).
- **Forced Colors Mode**: Include `@media (forced-colors: active)` fallback mapping borders/focus/badges to `Canvas`, `CanvasText`, `ButtonText`, `Highlight`, `GrayText` so nothing loses boundaries when shadows disappear.
- **Scrollbars**: Set `scrollbar-color` with `@supports not (scrollbar-color: auto)` WebKit fallback (NEVER animate `scrollbar-color`).

### 2.3 Typography, Spacing & Shape Tokens
- `--font-sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", "Segoe UI", Roboto, sans-serif;`
- `--font-mono: ui-monospace, "SF Mono", "JetBrains Mono", Menlo, Consolas, monospace;`
- **Font sizes MUST use `rem` / `clamp()`** (NO `px` on `font-size`!):
  - `--text-xs: 0.75rem;` (12px)
  - `--text-sm: 0.8125rem;` (13px)
  - `--text-base: 0.875rem;` (14px)
  - `--text-md: 0.9375rem;` (15px)
  - `--text-lg: clamp(1rem, 0.9rem + 0.4vw, 1.25rem);`
  - `--text-kpi: clamp(1.375rem, 1.2rem + 0.7vw, 1.75rem);`
- Unitless `line-height: 1.5` on `body`, `1.25` on headings. `text-wrap: balance` ONLY on headings (`h1, h2, h3`), `text-wrap: pretty` on `.prose-copy` paragraphs.
- Radii: `--radius-sm: 0.5rem; --radius-md: 0.75rem; --radius-lg: 1rem; --radius-pill: 999px;`, with `corner-shape: squircle;` as progressive enhancement on cards, buttons, and dialogs.
- **NEVER** set fixed `height` / `block-size` on text-bearing controls (buttons, tabs, badges, cards); use `min-block-size` and padding so 200% zoom and WCAG 1.4.12 text spacing never clip.

### 2.4 Locked Spacing Scale, Layout Metrics & Shared Contracts (FINAL — No Ambiguities Remaining)
- Spacing tokens (`styles/tokens.css`):
  `--space-1: 0.25rem; --space-2: 0.5rem; --space-3: 0.75rem; --space-4: 1rem; --space-5: 1.25rem; --space-6: 1.5rem;`
- Layout padding & gaps:
  - `.compact-header`: `padding: 0.75rem 1rem; gap: 0.75rem;`
  - `.nav-tabs`: `padding: 0.375rem 1rem 0.625rem; gap: 0.375rem;`
  - `.stage-content` (compact `< 52rem`): `padding: 0.875rem 1rem 1.5rem; gap: 0.875rem;`
  - `.rail` (desktop `>= 52rem`): `padding: 1.25rem 1rem; gap: 1rem;`
  - `.stage-header` (desktop): `padding: 1rem 1.5rem; gap: 1rem;`
  - `.stage-content` (desktop): `padding: 1.25rem 1.5rem 2rem; gap: 1.25rem;`
- Component padding & gaps:
  - `.card`: `padding: 1rem 1.125rem; gap: 0.75rem;`
  - `.kpi`: `padding: 0.875rem 1rem; gap: 0.25rem;`
  - `.btn`: `min-block-size: 2.25rem; padding: 0.45rem 0.875rem; gap: 0.375rem;`; `.btn-sm`: `min-block-size: 1.875rem; padding: 0.3rem 0.65rem;`
  - Inputs/select/textarea: `min-block-size: 2.25rem; padding: 0.45rem 0.75rem;`
  - `<dialog>`: `padding: 0; max-inline-size: min(34rem, calc(100vw - 2rem));` (`#dialog-transcript`: `max-inline-size: min(46rem, calc(100vw - 2rem));`), inner `.dialog-header`/`.dialog-body`/`.dialog-footer`: `padding: 1rem 1.25rem; gap: 0.75rem;`
- Toast popover fallback class: `.toast:where(:popover-open, .is-open)` (JS adds/removes class `is-open` when `showPopover` is unavailable).
- Exact View Titles & Subtitles (`#stage-title` / `#stage-subtitle`):
  - `inbox`: `"收件箱与实时状态"` / `"待审批工具调用、MCP 问答与四引擎运行概览"`
  - `sessions`: `"多引擎会话"` / `"统一查看、搜索并追问 Antigravity、Codex、Claude Code 与 DeepSeek 任务"`
  - `devices`: `"设备与网络安全"` / `"管理局域网 HTTPS 加密指纹、配对二维码与已授权设备"`
  - `settings`: `"审批策略与通知"` / `"配置自动放行规则、命令正则白名单与 Bark 离线推送"`
- Exact `providerMeta(provider)` map:
  - `antigravity`: `{ id: 'antigravity', label: 'Antigravity', shortLabel: 'AGY', colorToken: '--provider-agy' }`
  - `codex`: `{ id: 'codex', label: 'Codex', shortLabel: 'Codex', colorToken: '--provider-codex' }`
  - `claude`: `{ id: 'claude', label: 'Claude Code', shortLabel: 'Claude', colorToken: '--provider-claude' }`
  - `deepseek`: `{ id: 'deepseek', label: 'DeepSeek', shortLabel: 'DeepSeek', colorToken: '--provider-deepseek' }`
- Exact `formatCountdown(expiresAtIso, totalSeconds = 120, createdAtIso = null)`:
  - `expiresMs = Date.parse(expiresAtIso)`; if `!Number.isFinite(expiresMs)` return `{ seconds: 0, ratio: 0 }`.
  - `createdMs = createdAtIso ? Date.parse(createdAtIso) : NaN`; `durationSec = Number.isFinite(createdMs) && expiresMs > createdMs ? (expiresMs - createdMs) / 1000 : totalSeconds`.
  - `seconds = Math.max(0, Math.ceil((expiresMs - Date.now()) / 1000))`; `ratio = Math.max(0, Math.min(1, seconds / Math.max(1, durationSec)))`.
- Shared DOM IDs & `data-*` attributes across all 3 workers:
  - Dialog close buttons: `button[data-dialog-close]`
  - Nav tabs: `button.nav-btn[data-view="inbox"|"sessions"|"devices"|"settings"]`, badges `#nav-badge-inbox`, `#nav-badge-sessions`, `#nav-badge-devices`
  - Panels: `#view-inbox`, `#view-sessions`, `#view-devices`, `#view-settings`
  - Provider filters in `#provider-filters`: `button.filter-pill[data-provider="all"|"antigravity"|"codex"|"claude"|"deepseek"]`
  - Engine cards in `#engines-list`: `button.engine-row[data-jump-provider="antigravity"|"codex"|"claude"|"deepseek"]`
  - Session rows in `#sessions-list`: `button.session-main[data-conv-id="<id>"]` + optional stop `button[data-cancel-conv="<id>"]`
  - Approvals in `#approvals-list`: `button[data-approval-action="allow"|"deny"|"ask"][data-approval-id="<id>"]`
  - Questions in `#questions-list`: `button[data-question-id="<id>"][data-question-option="<opt>"]` + optional `form[data-question-form="<id>"]` with `input[name="freeText"]`
  - Devices in `#devices-list`: `button[data-revoke-device-id="<id>"][data-revoke-device-name="<name>"]`
  - Network info container: `#network-info`; copy buttons anywhere: `button[data-copy-text="<text>"][data-copy-label="<label>"]`
- Section 5 Content-Type assertions MUST assert the full header with `; charset=utf-8` (`text/html; charset=utf-8`, `text/css; charset=utf-8`, `text/javascript; charset=utf-8`).

---

## 3. Information Architecture & Responsive Layout (`index.html` & `styles.css`)

The app root is `<div id="app" class="app-shell">` with `container-type: inline-size; container-name: shell; min-block-size: 100dvh;`.

### 3.1 Two Adaptive Modes via `@container shell`
1. **Compact / Aux Pane Mode (`< 52rem` — fits 320px–831px, ideal for Antigravity Aux Pane & mobile Safari)**:
   - Sticky top header bar (`.compact-header`): Connection dot + Host title + compact mode toggle (`在桌` / `离开`) + `+ 配对` icon-text button (admin only).
   - Sticky segmented 4-tab bar (`.nav-tabs`, `role="tablist"`):
     - `inbox` (**收件箱**, badge `#nav-badge-inbox`)
     - `sessions` (**会话**, badge `#nav-badge-sessions`)
     - `devices` (**设备**, badge `#nav-badge-devices`)
     - `settings` (**策略**, no badge)
   - Single-column workspace stage (`.stage-content`).
2. **Desktop Mission Control Mode (`@container shell (inline-size >= 52rem)`)**:
   - CSS Grid: `grid-template-columns: 15.5rem minmax(0, 1fr);`
   - Left persistent sidebar `.rail`:
     - Brand mark (crisp inline SVG radar/bridge icon) + Hostname (`#host-title`) + Live status pill (`#conn-status-pill` with `#conn-dot` + `#host-subtitle`) + TLS badge (`#tls-badge`).
     - Vertical navigation list (reusing the SAME 4 `.nav-btn` elements — do NOT duplicate buttons in DOM!).
     - Rail footer: Mode segmented switch (`#btn-mode-desk`, `#btn-mode-remote`), primary `+ 配对新设备` button (`#btn-open-pair-dialog`, admin only), and `退出当前设备` (`#btn-unpair-self`, non-admin paired web client only).
   - Right `.stage`:
     - Top `.stage-header`: Active view title (`#stage-title`), subtitle (`#stage-subtitle`), and view-contextual quick actions (e.g. Refresh button `#btn-refresh-all`, `+ 新建任务` button `#btn-open-new-conv`).
     - Multi-column content grids inside panels where space allows (e.g. 2-column inbox/engines overview, 2-column settings cards).

### 3.2 LAN Web Pairing Gate (`#lan-pair-gate`)
- Shown ONLY on non-loopback browsers when unpaired (replaces `.workspace-frame` via `[hidden]` attribute — use HTML `hidden` attribute, NOT `.hidden` hacks).
- Centered elevated card (`max-inline-size: 26rem; margin: auto;`) with:
  - Lock/device SVG icon, host name (`#gate-host-name`), instructions.
  - Form `#lan-pair-form`: `#lan-pair-code` (`inputmode="numeric" autocomplete="one-time-code" maxlength="6" pattern="[0-9]{6}"`), `#lan-device-name`, submit button, inline error banner `#lan-pair-error` (with warning icon + text, never color alone).

### 3.3 The 4 Workspace Panels (`<section class="view-panel" data-view="...">`)
Use `hidden` attribute on inactive panels (and `aria-selected` / `aria-controls` on nav buttons).

1. **Panel 1: `inbox` (`#view-inbox`)**
   - **KPI Telemetry Strip** (`.kpi-grid`, 3 cards):
     - Pending actions (`#kpi-pending`, highlights warm/red when > 0)
     - Running / Total sessions (`#kpi-sessions`)
     - Online / Paired devices (`#kpi-devices`)
   - **Split Workspace** (`.inbox-grid` — 1 col compact, `minmax(0, 1.35fr) minmax(17rem, 0.85fr)` on wide):
     - **Primary Column**:
       - `#approvals-section`: Header + `#approvals-count-badge` + `#approvals-list` (each item shows risk badge with icon + text, tool name, remaining countdown bar & seconds, conversation/cwd metadata, dark/tinted `<pre class="code-block">` summary, action buttons: `允许 Approve` / `拒绝 Deny` / `回电脑审`). Clean empty state when 0.
       - `#questions-section` (`hidden` when empty): Header + `#questions-count-badge` + `#questions-list` (question prompt, option buttons, PLUS optional free-text input + send button when `q.allowFreeText` is true!).
     - **Secondary Column (`Engine & Bridge Health`)**:
       - `#engines-card`: 4-row engine status list (`#engines-list`) showing **Antigravity**, **Claude Code**, **Codex**, **DeepSeek** with distinct engine icon+tint, live availability status (`已就绪` / `未安装`), and session count — clicking any engine jumps directly to the `sessions` view pre-filtered to that engine!
       - Quick Action bar: `+ 新建任务` (`#btn-quick-new-conv`) & `打开配对二维码` (`#btn-quick-pair`, admin only).

2. **Panel 2: `sessions` (`#view-sessions`)**
   - **Filter & Search Toolbar** (`.sessions-toolbar`):
     - Provider filter segmented strip (`#provider-filters`): `all` (`全部`), `antigravity` (`AGY`), `codex` (`Codex`), `claude` (`Claude`), `deepseek` (`DeepSeek`), each displaying live count.
     - Search input (`#sessions-search`, `type="search"`, placeholder `"搜索标题、目录或消息…"`).
     - Buttons: `#btn-refresh-convs` (`刷新`) and `#btn-open-new-conv-inline` (`+ 新建任务`).
   - **Sessions List** (`#sessions-list`, clean structured list rows):
     - Each row is a keyboard-accessible `<button type="button" class="session-row">` (or row with clickable main area + stop button when running & cancellable) displaying:
       - Provider icon badge (with accessible label), Title, Project directory basename chip, Relative timestamp (`Intl.RelativeTimeFormat`), Last message preview (1-line clamped), Run state pill (`运行中` with subtle spinner / `待审批` / `空闲`).
     - Clicking a session opens the **Session Transcript Dialog (`#dialog-transcript`)**!

3. **Panel 3: `devices` (`#view-devices`)**
   - **Network & Security Card** (`#network-card`, admin only):
     - Shows TLS status badge (`HTTPS 证书指纹锁定` vs `HTTP 明文`), truncated SHA-256 fingerprint + copy button (`data-copy`), LAN address chips + copy buttons, Tailscale address chips + copy buttons, and Remote VPS Tunnel status (`127.0.0.1:<remoteProxyPort>` active indicator if configured).
     - Primary button `#btn-start-pair` (`生成配对二维码`) which starts pairing AND opens `#dialog-pairing`.
   - **Paired Devices Card** (`#devices-card`):
     - List (`#devices-list`) showing each device's type icon (`iOS` / `Watch` / `Web`), name, online/offline status badge (icon + text), relative last-seen time, and `撤销` button (`data-revoke-id`, opens `#dialog-confirm-revoke` confirmation modal instead of immediately deleting!).

4. **Panel 4: `settings` (`#view-settings`)**
   - 2-column grid on wide (`@container shell (inline-size >= 52rem)`), 1-column on compact:
   - **Approval Policy Card** (`#rules-card`):
     - Native `<input type="checkbox" switch>` controls (styled consistently via CSS fallback when native `switch` is unsupported):
       - `#rule-respect-turbo` — 跟随 Antigravity Turbo 模式（仅作用于 Antigravity）
       - `#rule-auto-readonly` — 自动放行只读工具（`read_file` / `Read` / `Grep` / `search_web` 等）
       - `#rule-auto-safe` — 安全自动放行（仅拦截高危命令与跨工作区写入）
     - Monospace `<textarea>` fields:
       - `#rule-allow-patterns` — 白名单命令正则（每行一条）
       - `#rule-deny-patterns` — 硬拒绝命令正则（每行一条）
     - Inline status message (`#rules-status`) + Save button (`#btn-save-rules`).
   - **Bark Offline Push Card** (`#bark-card`):
     - Native `<input type="checkbox" switch>`:
       - `#bark-enabled` — 启用 Bark 推送（仅在离开模式推送）
       - `#bark-on-stop` — 任务完成 / AI 回复结束时推送
       - `#bark-on-approval` — 需要远程审批时推送
       - `#bark-on-question` — MCP 远程提问时推送
       - `#bark-on-error` — 任务异常中断时推送
     - Text inputs:
       - `#bark-endpoint` — Bark 推送链接或 Device Key（支持直接粘贴 `https://api.day.app/YourKey`）
       - `#bark-group` — 分组名称（默认 `Antigravity`）
     - Inline status (`#bark-status`) + Buttons: `#btn-test-bark` (`测试推送`) & `#btn-save-bark` (`保存配置`).

### 3.4 Native `<dialog closedby="any">` Modals (Mandatory Light-Dismiss Fallback!)
All 4 dialogs live directly under `<body>`, use `closedby="any"` + `aria-labelledby`, open via `.showModal()`, and have an explicit visible Close button (`×`):
1. **`#dialog-pairing`**: QR Code SVG (`#qr-container`), formatted 6-digit code (`#pair-code-display`, spaced `123 456`), live countdown (`#pair-countdown`), copyable URI (`#pair-uri-display`, `#btn-copy-pair-uri`), and `#btn-cancel-pair` (`取消配对`).
2. **`#dialog-new-conv`**: Form `#new-conv-form` with:
   - Engine selector (`#new-conv-provider`: `antigravity`, `codex`, `claude`, `deepseek`)
   - Model `<select>` (`#new-conv-model`, populated from `/api/v1/local/models` or `/api/v1/models`, default `"默认模型"`)
   - Working directory `<input list="workspace-datalist" id="new-conv-cwd">` + `<datalist id="workspace-datalist">` populated from `/api/v1/local/workspaces` or `/api/v1/workspaces`
   - Optional title (`#new-conv-title`)
   - Prompt `<textarea id="new-conv-prompt" rows="4" required>`
   - Inline error (`#new-conv-error`) + Submit (`发起任务`) & Cancel buttons.
3. **`#dialog-transcript`**:
   - Header: Provider badge, conversation title (`#transcript-title`), project path (`#transcript-meta`), run state badge (`#transcript-state`), Stop button (`#btn-transcript-cancel`, shown only when running & provider is `codex`/`claude`/`deepseek`), Close button.
   - Body: Scrollable `#transcript-messages` displaying chat bubbles (user right-aligned accent tint, assistant left-aligned surface card, tool calls as compact single-line pills, errors as danger banners).
   - Footer: Follow-up form (`#transcript-reply-form`) with `#transcript-reply-input` and Send button.
4. **`#dialog-confirm-revoke`**:
   - Confirms revoking device `#revoke-device-name` before issuing `DELETE`, with Cancel and destructive Confirm (`#btn-confirm-revoke`) buttons.

### 3.5 Native `popover="manual"` Toast Stack & Screen Reader Announcements
- Container `<div id="toast-region" class="toast-region" role="region" aria-label="系统通知"></div>`
- Pre-populated visually hidden live region `<div id="sr-announcer" class="sr-only" aria-live="polite" aria-atomic="true"></div>` (used as fallback when `document.ariaNotify` is unavailable).
- Toasts are created dynamically with `el.setAttribute('popover', 'manual')` (using `setAttribute`, never IDL `.popover` directly before feature check), shown via `el.showPopover?.()` (with CSS fallback class if `showPopover` is missing), include an explicit dismiss button (`×`), pause auto-dismiss (4s) while hovered or focused, and NEVER fire while a modal `<dialog>` is open (`document.querySelector('dialog[open]')`).

---

## 4. Module Interface Contracts (`js/api.js`, `js/views.js`, `app.js`)

### 4.1 `plugin/sidecars/lan-bridge/src/ui/js/api.js` (ESM exports)
- `createInitialState()`: returns reactive plain state object containing:
  - `isAdmin`, `isPluginPane`, `token`, `deviceId`, `activeView` (`'inbox'`), `providerFilter` (`'all'`), `searchQuery` (`''`)
  - `connState` (`'connecting'`), `connSubtitle`
  - `mode` (`'remote'`), `hostName`, `port`, `webUiPort`, `remoteProxyPort`, `tlsEnabled`, `tlsFingerprint`
  - `codexAvailable`, `claudeAvailable`, `deepseekAvailable`
  - `lanAddresses`, `tailscaleAddresses`, `pairingSession`
  - `pendingApprovals`, `pendingQuestions`, `conversations`, `devices`, `rules`, `notifications`
  - `models` (`{ antigravity: [], codex: [], claude: [], deepseek: [] }`), `workspaces` (`[]`)
  - `activeTranscriptId` (`null`), `transcriptItems` (`[]`), `transcriptLoading` (`false`)
  - `ws`, `reconnectTimer`, `pollTimer`, `countdownTimer`
- `storageGet(key)`, `storageSet(key, val)`, `storageRemove(key)` (safe `localStorage` wrappers)
- `apiPrefix(state)` -> `state.isAdmin ? '/api/v1/local' : '/api/v1'`
- `apiFetch(state, path, options)` -> adds `X-Client-Platform: web`, `X-Protocol-Version: 1`, `X-Client-Capabilities: deepseek,claude`, and `Authorization: Bearer ...` when `!state.isAdmin && state.token`.
- `formatRelativeTime(isoString)` -> uses `Intl.RelativeTimeFormat('zh-CN', { numeric: 'auto' })` with safe fallback.
- `formatCountdown(expiresAtIso)` -> returns `{ seconds, ratio }` for countdown pill/progress bar.
- `formatPairingCode(code)` -> `'123456'` -> `'123 456'`.
- `el(tag, attrs, ...children)` -> **Safe DOM factory** (sets `textContent` for strings, never `innerHTML`; handles `className`, `dataset`, `aria*`, boolean attrs like `hidden`/`disabled`, and event listeners).
- `clearAndAppend(container, ...nodes)` -> replaces children safely via `container.replaceChildren(...)`.
- `providerMeta(provider)` -> returns `{ id, label, shortLabel, colorToken }` for `'antigravity' | 'codex' | 'claude' | 'deepseek'`.
- `buildBarkPayload({ enabled, endpoint, group, sound, onStop, onApproval, onQuestion, onError })` -> parses Bark URL or raw key cleanly into `{ bark: { ... } }`.

### 4.2 `plugin/sidecars/lan-bridge/src/ui/js/views.js` (ESM exports)
Imports helpers from `./api.js`. Exports pure DOM rendering functions (all using `el()` / `clearAndAppend()` — **ZERO `innerHTML` except calling `window.renderQrSvg(uri)` into `#qr-container`**):
- `renderShellHeader(state)`
- `renderNavigation(state)`
- `renderKpis(state)`
- `renderApprovals(state)`
- `renderQuestions(state)`
- `renderEngines(state)`
- `renderSessions(state)`
- `renderDevices(state)`
- `renderNetwork(state)`
- `renderPairingDialog(state)`
- `renderRulesForm(state)`
- `renderBarkForm(state)`
- `renderNewConvOptions(state)`
- `renderTranscriptDialog(state)`
- `renderAll(state)`

### 4.3 `plugin/sidecars/lan-bridge/src/ui/app.js` (ESM entrypoint)
- Loaded via `<script type="module" src="/ui/app.js"></script>` (after `<script defer src="/ui/qr.js"></script>`).
- Implements:
  - `withViewTransition(fn)` (checks `document.startViewTransition` and `prefers-reduced-motion: reduce`).
  - `installDialogLightDismissFallback()` (implements the exact `closedBy in HTMLDialogElement.prototype` check + bounding rect backdrop click close for Safari!).
  - `showToast(message, { tone = 'info', durationMs = 4000 })` (uses `popover="manual"`, suppresses while `dialog[open]` exists, pauses on hover/focus, announces via `document.ariaNotify` or `#sr-announcer`).
  - Full WebSocket + Aux Pane polling lifecycle (preserving `plugin:` protocol Aux Pane behavior from legacy `app.js` so Antigravity sidebar never breaks!).
  - Handles all WebSocket events: `snapshot`, `approval.requested`, `approval.resolved`, `question.requested`, `question.answered`, `conversation.updated`, `conversation.deleted`, `transcript.delta`, `mode.changed`.
  - Complete event delegation for all buttons, forms, dialogs, copy buttons, provider filter pills, search input, session transcript viewer, follow-up reply, cancel task, rules save (with client-side RegExp validation before PUT), Bark save/test, device revoke confirmation.

---

## 5. Automated Verification Plan (`test/web-ui.test.mjs`)
- Verify all 9 static UI routes on live `Bridge` serve `200` with exact `content-type` (`text/html`, `text/css`, `text/javascript`) and `x-content-type-options: nosniff`.
- Verify `index.html` contains `<meta name="color-scheme" content="light dark">`, `type="module"`, `closedby="any"` on all 4 `<dialog>` elements, `role="region"` toast container, `aria-live` announcer, and `<input type="checkbox" switch>`.
- Verify `styles/tokens.css` & `styles/components.css` use `@layer`, `color-scheme: light dark`, `light-dark(`, `@container shell`, `color-mix(in oklab`, `forced-colors: active`, `prefers-reduced-motion`, and NEVER use `in oklch` or bare `* {` global resets.
- Verify `js/api.js` pure helpers (`formatPairingCode`, `formatRelativeTime`, `buildBarkPayload`, `providerMeta`, `apiPrefix`) via direct Node ESM import.
- Verify `js/views.js` and `app.js` pass `node --check`, contain NO `alert(`, and `views.js` contains NO unsafe `innerHTML` string interpolation of untrusted data (only QR SVG container).
- Verify local admin endpoints `/api/v1/local/models`, `/api/v1/local/workspaces`, `/api/v1/local/conversations/:id/transcript` work on loopback and return `403` on remote proxy listener!
