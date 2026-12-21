#!/bin/sh
set -eu

PLUGINS_DIR="${ANTIGRAVITY_PLUGINS_DIR:-$HOME/.gemini/config/plugins}"
CONFIG_PATH="${ANTIGRAVITY_CONFIG_PATH:-$HOME/.gemini/config/config.json}"
TARGET_LINK="$PLUGINS_DIR/antigravity-lan-remote"

if [ -L "$TARGET_LINK" ] || [ -e "$TARGET_LINK" ]; then
  rm -rf "$TARGET_LINK"
  echo "Removed $TARGET_LINK"
else
  echo "Plugin not installed at $TARGET_LINK"
fi

if [ -f "$CONFIG_PATH" ]; then
  BACKUP_PATH="${CONFIG_PATH}.bak.$(date +%Y%m%d%H%M%S)"
  cp "$CONFIG_PATH" "$BACKUP_PATH"
  echo "Backed up config to $BACKUP_PATH"

  /usr/bin/python3 - "$CONFIG_PATH" <<'PY'
import json
import os
import sys

config_path = sys.argv[1]
with open(config_path, "r", encoding="utf-8") as f:
    raw = f.read().strip()
    data = json.loads(raw) if raw else {}

if isinstance(data, dict) and isinstance(data.get("sidecars"), dict):
    data["sidecars"].pop("antigravity-lan-remote/lan-bridge", None)
    tmp_path = config_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp_path, config_path)
    print(f"Removed sidecar config from {config_path}")
PY
fi

echo "Uninstall complete."
