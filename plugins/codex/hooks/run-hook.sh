#!/bin/sh
set -eu

fallback() {
  case "$event" in
    mcp)
      printf '%s\n' 'LAN Remote Bridge MCP runner unavailable' >&2
      return 1
      ;;
    *)
      printf '{}\n'
      ;;
  esac
}

find_bridge() {
  pointer=
  if [ -r "$plugin_dir/.bridge-root" ]; then
    IFS= read -r pointer < "$plugin_dir/.bridge-root" || true
  fi

  for candidate in "${AGY_REMOTE_BRIDGE_ROOT:-}" "$plugin_dir/../.." "$pointer" \
    "${HOME:-}/.gemini/config/plugins/antigravity-lan-remote"; do
    [ -n "$candidate" ] || continue
    for root in "$candidate" "$candidate/plugin"; do
      if [ -x "$root/hooks/run-node.sh" ] && [ -r "$root/hooks/codex-hook.mjs" ]; then
        CDPATH= cd -P -- "$root" && pwd
        return
      fi
    done
  done
  return 1
}

event=${1:-}
plugin_dir=$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd) || { fallback; exit $?; }
bridge=$(find_bridge) || { fallback; exit $?; }

case "$event" in
  mcp)
    [ -x "$bridge/mcp/run-mcp.sh" ] || { fallback; exit $?; }
    exec "$bridge/mcp/run-mcp.sh"
    ;;
  pre-tool-use)
    # The shared resolver identifies Antigravity's pre-tool hook by filename.
    if output=$("$bridge/hooks/run-node.sh" "$bridge/hooks/codex-hook.mjs" "$event") &&
      [ -n "$output" ]; then
      printf '%s\n' "$output"
    else
      fallback
    fi
    ;;
  session-start|post-tool-use|stop)
    "$bridge/hooks/run-node.sh" "$bridge/hooks/codex-hook.mjs" "$event" || fallback
    ;;
  *)
    fallback
    ;;
esac
