# Antigravity LAN Remote — Agent Guidance

When the `antigravity-lan-remote` MCP tool `ask_remote_user` is available and you need the user to choose among concrete technical options or confirm an execution plan while they may be away from their Mac:

1. Prefer calling `ask_remote_user(question, options, allowFreeText, timeoutSec)` when the user is in Remote Mode (or when an explicit remote confirmation is helpful) so the question is pushed directly to their iPhone and Apple Watch.
2. Keep `question` concise (1–2 sentences) and provide 2–4 crisp, self-explanatory `options` so the user can tap an answer on Apple Watch in one touch.
3. If `ask_remote_user` returns `status: "deferred_to_mac"`, `"timeout"`, or `"unavailable"` (for example when the user is in Desk Mode or no mobile device is connected), gracefully fall back to asking the user directly in the desktop chat.
4. Never include raw secrets, tokens, or credentials in `question` or `options`.
