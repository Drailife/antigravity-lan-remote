#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
NODE_WRAPPER="$SCRIPT_DIR/../hooks/run-node.sh"

if [ -x "$NODE_WRAPPER" ]; then
  exec "$NODE_WRAPPER" "$SCRIPT_DIR/server.mjs" "$@"
fi

echo "antigravity-lan-remote MCP: run-node.sh not found." >&2
exit 1
