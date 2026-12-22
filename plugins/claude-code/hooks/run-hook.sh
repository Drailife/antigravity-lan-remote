#!/bin/sh
set -eu

find_versioned_node() {
  [ -d "$1" ] || return 0
  for version_dir in "$1"/v*; do
    candidate="$version_dir/$2"
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
    fi
  done | /usr/bin/sort -Vr | {
    if IFS= read -r newest; then printf '%s\n' "$newest"; fi
  }
}

find_node() {
  if [ -n "${AGY_REMOTE_NODE_BIN:-}" ] && [ -f "$AGY_REMOTE_NODE_BIN" ] && [ -x "$AGY_REMOTE_NODE_BIN" ]; then
    printf '%s\n' "$AGY_REMOTE_NODE_BIN"
    return
  fi
  if command -v node >/dev/null 2>&1; then
    command -v node
    return
  fi

  for candidate in "${HOMEBREW_PREFIX:+$HOMEBREW_PREFIX/bin/node}" \
    "${VOLTA_HOME:-${HOME:-}/.volta}/bin/node" \
    "${NVM_BIN:+$NVM_BIN/node}" "${FNM_MULTISHELL_PATH:+$FNM_MULTISHELL_PATH/bin/node}"; do
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return
    fi
  done

  node_bin=$(find_versioned_node "${NVM_DIR:-${HOME:-}/.nvm}/versions/node" bin/node)
  if [ -n "$node_bin" ]; then
    printf '%s\n' "$node_bin"
    return
  fi
  for fnm_root in "${FNM_DIR:-}" "${XDG_DATA_HOME:-${HOME:-}/.local/share}/fnm" \
    "${HOME:-}/Library/Application Support/fnm" "${HOME:-}/.fnm"; do
    [ -n "$fnm_root" ] || continue
    node_bin=$(find_versioned_node "$fnm_root/node-versions" installation/bin/node)
    if [ -n "$node_bin" ]; then
      printf '%s\n' "$node_bin"
      return
    fi
  done

  for candidate in /opt/homebrew/bin/node /usr/local/bin/node; do
    if [ -f "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return
    fi
  done
  return 1
}

find_bridge_script() {
  for root in "${AGY_REMOTE_BRIDGE_ROOT:-}" "$hook_dir/../../.." "$installed_bridge"; do
    [ -n "$root" ] || continue
    for script in "$root/$1" "$root/plugin/$1"; do
      if [ -f "$script" ] && [ -r "$script" ]; then
        printf '%s\n' "$script"
        return
      fi
    done
  done
  return 1
}

fallback() {
  case "$event" in
    mcp)
      printf '%s\n' 'LAN Remote MCP could not start. Check the Node.js and bridge installations.' >&2
      exit 1
      ;;
    *) printf '{}\n' ;;
  esac
  exit 0
}

event=${1:-}
case "$event" in
  session-start|pre-tool-use|post-tool-use|stop) entry=hooks/claude-hook.mjs ;;
  mcp) entry=mcp/run-mcp.sh ;;
  *) fallback ;;
esac

case "$0" in
  */*) script_dir=${0%/*} ;;
  *) script_dir=. ;;
esac
hook_dir=$(CDPATH= cd -P -- "$script_dir" && pwd) || fallback
installed_bridge="${HOME:-}/.gemini/config/plugins/antigravity-lan-remote"
if [ -f "$installed_bridge" ] && [ -r "$installed_bridge" ]; then
  IFS= read -r pointer < "$installed_bridge" || :
  case "$pointer" in
    /*) installed_bridge=$pointer ;;
    ?*) installed_bridge="${installed_bridge%/*}/$pointer" ;;
  esac
fi

node_bin=$(find_node) || fallback
if ! script=$(find_bridge_script "$entry"); then
  [ "$event" = session-start ] || fallback
  script=$(find_bridge_script hooks/ensure-bridge.mjs) || fallback
fi
if [ "$event" = mcp ]; then
  export AGY_REMOTE_NODE_BIN="$node_bin"
  exec /bin/sh "$script"
fi

output=$("$node_bin" "$script" "$event") || fallback
[ -n "$output" ] || fallback
printf '%s\n' "$output"
