---
name: lan-remote
description: Open the LAN Remote control panel, check bridge status, pair a device, switch Remote/Desk mode, or ask a paired LAN Remote user for a decision.
---

Use the `lan-remote` MCP tools when the user invokes `/lan-remote`, asks to open the LAN Remote panel / pair a phone / switch Remote or Desk mode, or when a decision is needed in remote mode:

- **Open panel / check status**: Call `open_remote_panel({ openBrowser: true })` (or `{ openBrowser: false }` for status only) and report the panel URL, mode (`remote` / `desk`), online device count, and active engine counts.
- **Pair a new device**: Call `open_remote_panel({ openBrowser: true, startPairing: true })` and present the 6-digit pairing code and panel URL.
- **Switch mode**: Call `set_remote_mode({ mode: "remote" | "desk" })`.
- **Ask a remote decision**: Call `ask_remote_user` with a concise `question` and clear `options` (set `allowFreeText: true` when helpful). Wait for the answer; if unavailable, timed out, or deferred to Mac, ask directly in the Codex conversation.
