#!/bin/sh
set -eu

REPO_ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
PLUGIN_SRC="$REPO_ROOT/plugin"
PLUGINS_DIR="${ANTIGRAVITY_PLUGINS_DIR:-$HOME/.gemini/config/plugins}"
CONFIG_PATH="${ANTIGRAVITY_CONFIG_PATH:-$HOME/.gemini/config/config.json}"
TARGET_LINK="$PLUGINS_DIR/antigravity-lan-remote"
MODE="symlink"
PROJECT_ID=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --copy)
      MODE="copy"
      ;;
    --symlink)
      MODE="symlink"
      ;;
    --project-id)
      shift
      PROJECT_ID="${1:-}"
      ;;
    -h|--help)
      cat <<'USAGE'
Usage: install-plugin.sh [--symlink | --copy] [--project-id <id>]

Installs the antigravity-lan-remote plugin into ~/.gemini/config/plugins/antigravity-lan-remote
and safely merges sidecar enablement into ~/.gemini/config/config.json with an automatic backup.
USAGE
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
  shift
done

chmod +x \
  "$PLUGIN_SRC/hooks/run-node.sh" \
  "$PLUGIN_SRC/sidecars/lan-bridge/run-bridge.sh" \
  "$PLUGIN_SRC/mcp/run-mcp.sh"

mkdir -p "$PLUGINS_DIR" "$(dirname -- "$CONFIG_PATH")"

if [ -L "$TARGET_LINK" ] || [ -e "$TARGET_LINK" ]; then
  rm -rf "$TARGET_LINK"
fi

if [ "$MODE" = "copy" ]; then
  cp -R "$PLUGIN_SRC" "$TARGET_LINK"
  echo "Copied plugin to $TARGET_LINK"
else
  ln -s "$PLUGIN_SRC" "$TARGET_LINK"
  echo "Symlinked $TARGET_LINK -> $PLUGIN_SRC"
fi

if [ -f "$CONFIG_PATH" ]; then
  BACKUP_PATH="${CONFIG_PATH}.bak.$(date +%Y%m%d%H%M%S)"
  cp "$CONFIG_PATH" "$BACKUP_PATH"
  echo "Backed up config to $BACKUP_PATH"
fi

/usr/bin/python3 - "$CONFIG_PATH" "$PROJECT_ID" <<'PY'
import json
import os
import sys

config_path = sys.argv[1]
project_id = sys.argv[2]

data = {}
if os.path.exists(config_path):
    with open(config_path, "r", encoding="utf-8") as f:
        raw = f.read().strip()
        if raw:
            data = json.loads(raw)

if not isinstance(data, dict):
    raise SystemExit(f"Expected JSON object in {config_path}")

sidecars = data.get("sidecars")
if not isinstance(sidecars, dict):
    sidecars = {}
    data["sidecars"] = sidecars

entry = sidecars.get("antigravity-lan-remote/lan-bridge")
if not isinstance(entry, dict):
    entry = {}

entry["enabled"] = True
if project_id:
    entry["projectId"] = project_id

sidecars["antigravity-lan-remote/lan-bridge"] = entry

tmp_path = config_path + ".tmp"
with open(tmp_path, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2, ensure_ascii=False)
    f.write("\n")
os.replace(tmp_path, config_path)
print(f"Updated {config_path} with sidecars['antigravity-lan-remote/lan-bridge'].enabled = true")
PY

echo "Installation complete. Restart Antigravity or reload plugins to start LAN Remote Bridge."
