#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
NODE_WRAPPER="$SCRIPT_DIR/../../hooks/run-node.sh"

if [ -x "$NODE_WRAPPER" ]; then
  exec "$NODE_WRAPPER" "$SCRIPT_DIR/src/index.mjs" "$@"
fi

# Fallback lookup if run-node.sh is missing
for candidate in "${AGY_REMOTE_NODE_BIN:-}" "$(command -v node 2>/dev/null || true)" /opt/homebrew/bin/node /usr/local/bin/node; do
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    exec "$candidate" "$SCRIPT_DIR/src/index.mjs" "$@"
  fi
done

if [ -d "$HOME/.nvm/versions/node" ]; then
  nvm_best="$(ls -1 "$HOME/.nvm/versions/node" 2>/dev/null | sort -V | tail -n 1 || true)"
  if [ -n "$nvm_best" ] && [ -x "$HOME/.nvm/versions/node/$nvm_best/bin/node" ]; then
    exec "$HOME/.nvm/versions/node/$nvm_best/bin/node" "$SCRIPT_DIR/src/index.mjs" "$@"
  fi
fi

echo "antigravity-lan-remote: Node.js not found in PATH, Homebrew, or nvm." >&2
exit 1
