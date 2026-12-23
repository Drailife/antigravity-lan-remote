#!/bin/sh
set -eu

repo_dir=$(CDPATH= cd -P -- "$(dirname -- "$0")/.." && pwd)
python_bin=$(command -v python3 || true)
for candidate in python3 python3.14 python3.13 python3.12 python3.11; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c 'import tomllib' 2>/dev/null; then
    python_bin=$(command -v "$candidate")
    break
  fi
done
if [ -z "$python_bin" ]; then
  printf '%s\n' 'Python 3 is required to merge native plugin configuration.' >&2
  exit 1
fi

exec "$python_bin" - "$repo_dir" "$@" <<'PY'
import argparse
import copy
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import sys
import tempfile

repo = Path(sys.argv[1])
name = "antigravity-lan-remote"
bridge = repo / "plugin"
providers = ("claude", "codex", "antigravity")
parser = argparse.ArgumentParser(
    prog="install-native-plugins.sh",
    description="Install local LAN Remote plugins. Codex config requires Python 3.11 or later.",
    allow_abbrev=False,
)
parser.add_argument("--all", action="store_true", help="select all providers (default)")
for provider in providers:
    parser.add_argument("--" + provider, action="store_true")
parser.add_argument("--dry-run", action="store_true")
parser.add_argument("--uninstall", action="store_true")
parser.add_argument("--home", type=Path, default=Path.home(), metavar="DIR")
options = parser.parse_args(sys.argv[2:])
target_home = options.home.resolve()
selected = providers if options.all else tuple(p for p in providers if getattr(options, p)) or providers
changes = []


def schedule(message, operation):
    changes.append((message, operation))


def check_parent(path):
    if not path.parent.resolve().is_relative_to(target_home):
        raise ValueError(f"Path leaves the selected home: {path}")


def occupied(path):
    return path.is_symlink() or path.exists()


def read_config(path):
    check_parent(path)
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError(f"Expected a regular configuration file: {path}")
    return path.read_bytes() if path.exists() else None


def save_config(path, before, after):
    if read_config(path) != before:
        raise ValueError(f"Configuration changed during installation: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".lan-remote-", delete=False) as out:
        tmp = Path(out.name)
        try:
            if before is not None:
                os.fchmod(out.fileno(), stat.S_IMODE(path.stat().st_mode))
            out.write(after)
            out.close()
            if before is None:
                os.link(tmp, path)
            else:
                timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
                backup = path.with_name(f"{path.name}.bak.{timestamp}")
                with os.fdopen(os.open(backup, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "wb") as file:
                    file.write(before)
                print(f"Backed up {path} to {backup}")
                os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate JSON key")
        result[key] = value
    return result


def json_object(raw, path):
    try:
        value = json.loads(raw, object_pairs_hook=unique_keys) if raw and raw.strip() else {}
    except ValueError as error:
        raise ValueError(f"Invalid JSON in {path}: {error}") from error
    if not isinstance(value, dict):
        raise ValueError(f"Expected a JSON object in {path}")
    return value


def json_section(config, key):
    result = config.get(key, {})
    if not isinstance(result, dict):
        raise ValueError(f"Expected {key} to be a JSON object")
    return result


def update_json(path, edit):
    before = read_config(path)
    config = json_object(before, path)
    original = copy.deepcopy(config)
    edit(config)
    if config != original:
        after = (json.dumps(config, indent=2, ensure_ascii=False, allow_nan=False) + "\n").encode()
        schedule(f"Update {path}", lambda: save_config(path, before, after))


def owned_link(path, source):
    return path.is_symlink() and path.resolve() == source.resolve()


def plan_link(path, source):
    check_parent(path)
    if options.uninstall:
        return owned_link(path, source)
    if occupied(path):
        print(f"Preserving existing {path}")
        return owned_link(path, source)
    if not source.is_dir():
        raise ValueError(f"Plugin directory is missing: {source}")

    def install_link():
        path.parent.mkdir(parents=True, exist_ok=True)
        path.symlink_to(source, target_is_directory=True)

    schedule(f"Link {path} to {source}", install_link)
    return True


def remove_link(path, source):
    if owned_link(path, source):
        path.unlink()


def plan_claude():
    source = repo / "plugins/claude-code"
    claude_dir = target_home / ".claude"
    link = claude_dir / "plugins" / name
    skill_source = source / "skills/lan-remote"
    skill_link = claude_dir / "skills/lan-remote"
    had_link = occupied(link)
    had_skill_link = occupied(skill_link)
    if not plan_link(link, source):
        return
    if skill_source.is_dir():
        plan_link(skill_link, skill_source)
    manifest = source / "hooks/hooks.json"
    groups_by_event = json_object(manifest.read_bytes(), manifest)["hooks"]
    # User settings don't have a plugin context, so persist the two paths in each hook command.
    for groups in groups_by_event.values():
        for group in groups:
            for handler in group["hooks"]:
                if "args" in handler:
                    command = handler["command"].replace("${CLAUDE_PLUGIN_ROOT}", str(link))
                    handler["args"] = [f"AGY_REMOTE_BRIDGE_ROOT={bridge}", command, *handler["args"]]
                    handler["command"] = "/usr/bin/env"
                    continue
                command = handler["command"].replace(
                    '"${CLAUDE_PLUGIN_ROOT}', shlex.quote(str(link)) + '"'
                ).replace("${CLAUDE_PLUGIN_ROOT}", shlex.quote(str(link)))
                handler["command"] = f"AGY_REMOTE_BRIDGE_ROOT={shlex.quote(str(bridge))} " + command

    marker = claude_dir / ".lan-remote-native-install.json"
    before_marker = read_config(marker)
    state = json_object(before_marker, marker)
    if before_marker is not None and state.get("bridge") != str(bridge):
        raise ValueError(f"Preserving existing {marker}")
    has_marker = before_marker is not None
    created_link = (not had_link) or state.get("link") is True
    created_skill_link = (skill_source.is_dir() and not had_skill_link) or state.get("skillLink") is True
    created_mcp = state.get("mcp") is True
    owned_hooks = state.get("hooks") if isinstance(state.get("hooks"), dict) else {}
    recorded_hooks = {k: list(v) for k, v in owned_hooks.items() if isinstance(v, list)}

    def edit_settings(config):
        hooks = json_section(config, "hooks")
        for event, groups in groups_by_event.items():
            existing = hooks.get(event, [])
            if not isinstance(existing, list):
                raise ValueError(f"Expected Claude hook event {event} to contain a list")
            if options.uninstall:
                removable = recorded_hooks.get(event, []) if has_marker else []
                if removable:
                    remaining = [group for group in existing if group not in removable]
                    if remaining != existing:
                        hooks[event] = remaining
            else:
                added = [group for group in groups if group not in existing]
                if added:
                    hooks[event] = existing + added
                    recorded_hooks[event] = recorded_hooks.get(event, []) + [
                        g for g in added if g not in recorded_hooks.get(event, [])
                    ]
        if hooks:
            config["hooks"] = hooks

    def edit_mcp(config):
        nonlocal created_mcp
        servers = json_section(config, "mcpServers")
        entry = {"type": "stdio", "command": "/bin/sh", "args": [str(bridge / "mcp/run-mcp.sh")]}
        if options.uninstall:
            if created_mcp and servers.get("lan-remote") == entry:
                del servers["lan-remote"]
        elif "lan-remote" not in servers:
            created_mcp = True
            servers["lan-remote"] = entry
            config["mcpServers"] = servers
        elif servers["lan-remote"] != entry:
            print("Preserving existing Claude Code MCP server lan-remote")

    update_json(claude_dir / "settings.json", edit_settings)
    update_json(target_home / ".claude.json", edit_mcp)
    if options.uninstall:
        if has_marker:
            schedule(
                f"Remove {marker}",
                lambda: marker.unlink() if read_config(marker) == before_marker else None,
            )
        if created_skill_link and has_marker:
            schedule(f"Remove {skill_link}", lambda: remove_link(skill_link, skill_source))
        if created_link and has_marker:
            schedule(f"Remove {link}", lambda: remove_link(link, source))
    elif created_link or created_skill_link or created_mcp or recorded_hooks:
        updated = {
            "bridge": str(bridge),
            "link": created_link,
            "skillLink": created_skill_link,
            "mcp": created_mcp,
            "hooks": recorded_hooks,
        }
        if updated != state:
            after_marker = (json.dumps(updated, indent=2, ensure_ascii=False) + "\n").encode()
            schedule(
                f"Record ownership in {marker}",
                lambda: save_config(marker, before_marker, after_marker),
            )


def plan_codex():
    try:
        import tomllib
    except ImportError as error:
        raise ValueError("Python 3.11 or later is required to validate Codex TOML.") from error

    source = repo / "plugins/codex"
    manifest = source / ".codex-plugin/plugin.json"
    version = json_object(manifest.read_bytes(), manifest)["version"]
    if not re.fullmatch(r"[0-9][0-9A-Za-z.+_-]*", version):
        raise ValueError("Invalid Codex plugin version")
    cache = target_home / ".codex/plugins/cache/local-plugins" / name / version
    check_parent(cache)
    if not options.uninstall and cache.parent.is_dir():
        other_versions = [path for path in cache.parent.iterdir() if path != cache and path.is_dir()]
        if other_versions:
            print(f"Preserving existing Codex installations in {cache.parent}")
            return

    # Codex's installed-version scan requires a real directory.
    expected = {
        path.relative_to(source): path.read_bytes() for path in source.rglob("*") if path.is_file()
    }
    expected[Path(".bridge-root")] = (str(bridge) + "\n").encode()
    directories = {parent for path in expected for parent in path.parents if parent != Path(".")}

    def pristine_cache():
        if cache.is_symlink() or not cache.is_dir():
            return False
        actual = {}
        for path in cache.rglob("*"):
            if path.is_symlink() or (not path.is_dir() and not path.is_file()):
                return False
            relative = path.relative_to(cache)
            if path.is_dir():
                if relative not in directories:
                    return False
            else:
                if relative not in expected:
                    return False
                actual[relative] = path.read_bytes()
        return actual == expected

    def install_cache():
        cache.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=cache.parent, prefix=".lan-remote-") as staging:
            staged = Path(staging) / "bundle"
            shutil.copytree(source, staged)
            (staged / ".bridge-root").write_bytes(expected[Path(".bridge-root")])
            if occupied(cache):
                raise ValueError(f"Codex cache appeared during installation: {cache}")
            staged.rename(cache)

    cache_pristine = False
    if occupied(cache):
        cache_pristine = pristine_cache()
        if not cache_pristine:
            print(f"Preserving existing Codex plugin cache {cache}")
            if not options.uninstall:
                return
    elif not options.uninstall:
        schedule(f"Install Codex plugin at {cache}", install_cache)

    config = target_home / ".codex/config.toml"
    before = read_config(config)
    text = (before or b"").decode()
    key = f"{name}@local-plugins"
    block = f'\n\n# BEGIN LAN Remote native plugin\n[plugins."{key}"]\nenabled = true\n# END LAN Remote native plugin\n'
    try:
        current = tomllib.loads(text)
        plugin_settings = current.get("plugins", {})
        if not isinstance(plugin_settings, dict):
            raise ValueError("Expected plugins to be a TOML table")
        after = text
        if options.uninstall:
            if text.count(block) == 1 and plugin_settings.get(key) == {"enabled": True}:
                prefix, suffix = text.split(block, 1)
                if prefix and suffix and not prefix.endswith("\n") and not suffix.startswith("\n"):
                    candidate = prefix + "\n" + suffix
                else:
                    candidate = prefix + suffix
                if key not in tomllib.loads(candidate).get("plugins", {}):
                    after = candidate
        elif key not in plugin_settings:
            after = text + block
            tomllib.loads(after)
        else:
            print(f"Preserving existing Codex configuration for {key}")
    except ValueError as error:
        raise ValueError(f"Cannot safely merge Codex TOML at {config}: {error}") from error
    if text != after:
        schedule(f"Update {config}", lambda: save_config(config, before, after.encode()))
    if options.uninstall and occupied(cache) and cache_pristine:
        if key in plugin_settings and after == text:
            print(f"Preserving {cache} for the existing Codex configuration")
        else:
            def remove_cache():
                if pristine_cache():
                    for relative in expected:
                        (cache / relative).unlink()
                    for directory in sorted(directories, key=lambda p: len(p.parts), reverse=True):
                        (cache / directory).rmdir()
                    cache.rmdir()
            schedule(f"Remove {cache}", remove_cache)


def plan_antigravity():
    directory = target_home / ".gemini/config"
    link = directory / "plugins" / name
    had_link = occupied(link)
    if not plan_link(link, bridge):
        return
    key = f"{name}/lan-bridge"
    entry = {"enabled": True}
    marker = directory / ".lan-remote-native-install.json"
    before = read_config(marker)
    state = json_object(before, marker)
    if before is not None and state.get("bridge") != str(bridge):
        raise ValueError(f"Preserving existing {marker}")
    created_link = not had_link or state.get("link") is True
    created_sidecar = state.get("sidecar") is True

    def edit(config):
        nonlocal created_sidecar
        sidecars = json_section(config, "sidecars")
        if options.uninstall:
            if created_sidecar and sidecars.get(key) == entry:
                del sidecars[key]
        elif key not in sidecars:
            created_sidecar = True
            sidecars[key] = entry
            config["sidecars"] = sidecars
        else:
            print(f"Preserving existing Antigravity configuration for {key}")

    update_json(directory / "config.json", edit)
    if options.uninstall:
        if before is not None:
            schedule(f"Remove {marker}",
                     lambda: marker.unlink() if read_config(marker) == before else None)
        if created_link:
            schedule(f"Remove {link}", lambda: remove_link(link, bridge))
    elif created_link or created_sidecar:
        updated = {"bridge": str(bridge), "link": created_link, "sidecar": created_sidecar}
        if updated != state:
            after = (json.dumps(updated) + "\n").encode()
            schedule(f"Record ownership in {marker}", lambda: save_config(marker, before, after))


try:
    plans = {"claude": plan_claude, "codex": plan_codex, "antigravity": plan_antigravity}
    for provider in selected:
        plans[provider]()
    for message, operation in changes:
        print(("[dry-run] " if options.dry_run else "") + message, flush=True)
        if not options.dry_run:
            operation()
    if "codex" in selected and not options.uninstall and not options.dry_run:
        print("Review the LAN Remote hooks in Codex with /hooks.")
except (OSError, ValueError, KeyError, RuntimeError, TypeError) as error:
    raise SystemExit(str(error)) from error
PY
