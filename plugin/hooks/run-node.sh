#!/bin/sh
set -eu

find_node() {
  if [ -n "${AGY_REMOTE_NODE_BIN:-}" ] && [ -x "$AGY_REMOTE_NODE_BIN" ]; then
    printf '%s\n' "$AGY_REMOTE_NODE_BIN"
    return 0
  fi

  if command -v node >/dev/null 2>&1; then
    command -v node
    return 0
  fi

  for candidate in /opt/homebrew/bin/node /usr/local/bin/node "$HOME/.volta/bin/node" "$HOME/.asdf/shims/node" "$HOME/.mise/shims/node"; do
    if [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  if [ -d "$HOME/.nvm/versions/node" ]; then
    nvm_best="$(ls -1 "$HOME/.nvm/versions/node" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$nvm_best" ] && [ -x "$HOME/.nvm/versions/node/$nvm_best/bin/node" ]; then
      printf '%s\n' "$HOME/.nvm/versions/node/$nvm_best/bin/node"
      return 0
    fi
  fi

  if [ -d "$HOME/.fnm/node-versions" ]; then
    fnm_best="$(ls -1 "$HOME/.fnm/node-versions" 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$fnm_best" ] && [ -x "$HOME/.fnm/node-versions/$fnm_best/installation/bin/node" ]; then
      printf '%s\n' "$HOME/.fnm/node-versions/$fnm_best/installation/bin/node"
      return 0
    fi
  fi

  return 1
}

NODE_BIN="$(find_node || true)"
SCRIPT="${1:-}"

if [ -z "$NODE_BIN" ]; then
  case "$SCRIPT" in
    *pre-tool-use*)
      printf '{"decision":"ask","reason":"Node.js runtime not found; deferring to Mac"}\n'
      ;;
    *)
      printf '{}\n'
      ;;
  esac
  exit 0
fi

exec "$NODE_BIN" "$@"
