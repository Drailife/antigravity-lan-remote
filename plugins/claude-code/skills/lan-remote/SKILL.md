---
name: lan-remote
description: Open the LAN Remote control panel, check bridge/device status, generate a pairing code, switch Remote/Desk mode, or ask a paired mobile user for a decision.
---

Use the `lan-remote` MCP tools whenever the user invokes `/lan-remote` or asks to open the LAN Remote panel, pair an iPhone/Apple Watch, check remote bridge status, or toggle Remote/Desk mode:

- **Open panel / check status**: Call `open_remote_panel({ openBrowser: true })` (or `{ openBrowser: false }` if the user only asked for terminal status). Present the panel URL (`https://127.0.0.1:18765/`), current mode (`remote` / `desk`), online devices, and synced engine counts clearly.
- **Pair a new device**: Call `open_remote_panel({ openBrowser: true, startPairing: true })` and display the 6-digit pairing code and panel URL so the user can scan the QR code in the browser or type the code on iPhone.
- **Switch mode**: Call `set_remote_mode({ mode: "remote" })` for Away/Remote Mode (mobile approvals & Bark notifications) or `set_remote_mode({ mode: "desk" })` for Desk Mode.
- **Ask the mobile user a decision**: While working in Remote Mode, call `ask_remote_user` with a concise `question` and 2–4 crisp `options`. If it returns `deferred_to_mac`, `timeout`, or `unavailable`, fall back to asking directly in Claude Code.
