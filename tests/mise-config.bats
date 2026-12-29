#!/usr/bin/env bats
# Contract tests for the mise bootstrap pilot preset (mise/config*.toml)
# and the agentbrew-ownership lint (scripts/lint-mise-preset.sh).

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_HOME"
  export REPO_ROOT="$BATS_TEST_DIRNAME/.."
  export PRESET="$REPO_ROOT/mise/config.toml"
  export FULL_PRESET="$REPO_ROOT/mise/config.full.toml"
  export OWNER_PRESET="$REPO_ROOT/mise/config.owner.toml"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# Flatten [bootstrap.settings.macos.defaults."domain"] and
# [[bootstrap.settings.macos.defaults_entries]] into "domain<TAB>key<TAB>value".
_read_mise_defaults() {
  python3 -I - "$PRESET" "$FULL_PRESET" <<'PY'
import json
from pathlib import Path
import re
import sys

for path in sys.argv[1:]:
    domain = None
    entry = None
    for raw in Path(path).read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.fullmatch(r'\[bootstrap\.settings\.macos\.defaults\."([^"]+)"\]', line)
        if m:
            domain = m.group(1)
            entry = None
            continue
        if line == "[[bootstrap.settings.macos.defaults_entries]]":
            entry = {}
            domain = None
            continue
        if line.startswith("["):
            domain = None
            entry = None
            continue
        if entry is not None:
            k, _, v = line.partition(" = ")
            entry[k] = v.strip('"')
            if k == "value":
                host = "\tcurrent" if entry.get("host") == "current" else ""
                print(f"{entry['domain']}\t{entry['key']}\t{entry['value']}{host}")
            continue
        if domain and " = " in line:
            k, _, v = line.partition(" = ")
            print(f"{domain}\t{json.loads(k)}\t{v}")
PY
}

@test "mise preset covers every data/macos-defaults.json row once, with exact types and host" {
  _read_mise_defaults > "$TEST_DIR/preset.tsv"
  python3 -I - "$REPO_ROOT/data/macos-defaults.json" "$TEST_DIR/preset.tsv" <<'PY'
import json
import sys

hook = {
    ("com.apple.dock", "autohide-time-modifier"),
    ("com.apple.dock", "expose-animation-duration"),
    ("NSGlobalDomain", "com.apple.springing.delay"),
    ("com.apple.screencapture", "location"),
    ("com.apple.Siri", "StatusMenuVisible"),
    ("com.apple.Siri", "UserHasDeclinedEnable"),
    ("com.apple.appstore", "ShowDebugMenu"),
    ("com.apple.appstore", "WebKitDeveloperExtras"),
}
rows = json.load(open(sys.argv[1]))
declared = {}
for line in open(sys.argv[2]):
    parts = line.rstrip("\n").split("\t")
    assert len(parts) in (3, 4), parts
    dom, key, val = parts[:3]
    host = parts[3] if len(parts) == 4 else ""
    assert (dom, key) not in declared, f"duplicate {dom} {key}"
    declared[(dom, key)] = (val, host)

assert len(rows) == 148
for row in rows:
    pair = (row["domain"], row["key"])
    if pair in hook:
        assert pair not in declared, f"hook key {pair} must not be declarative"
        continue
    assert pair in declared, f"missing {pair}"
    val, host = declared[pair]
    v = row["value"]
    if row["type"] == "bool":
        want = "true" if v else "false"
    elif row["type"] == "float":
        want = repr(float(v))
        assert "." in val, f"float {pair} written as TOML integer: {val}"
    elif row["type"] == "int":
        want = str(v)
    else:
        want = json.dumps(v)
    assert val == want, f"{pair}: want {want}, got {val}"
    assert host == ("current" if row.get("currenthost") else ""), f"host mismatch {pair}"
extra = set(declared) - {(r["domain"], r["key"]) for r in rows}
assert not extra, f"declared but not in macos-defaults.json: {sorted(extra)}"
print(f"checked {len(declared)} declarative + {len(hook)} hook-managed defaults")
PY
}

@test "mise preset declares every Brewfile.core and Brewfile.full package" {
  python3 -I - "$REPO_ROOT/Brewfile.core" "$REPO_ROOT/Brewfile.full" "$PRESET" "$FULL_PRESET" <<'PY'
import re
import sys

def brewfile(path):
    out = set()
    for line in open(path):
        m = re.match(r'^(brew|cask) "([^"]+)"', line.strip())
        if m:
            kind, name = m.groups()
            out.add(("brew-cask" if kind == "cask" else "brew", name))
    return out

def preset(path):
    text = open(path).read().split("[bootstrap.packages]", 1)[1].split("\n[", 1)[0]
    return set(re.findall(r'"(brew(?:-cask)?):([^"]+)"\s*=', text))

core = brewfile(sys.argv[1])
full = brewfile(sys.argv[2])
base_pkgs = preset(sys.argv[3])
full_pkgs = preset(sys.argv[4])
assert core <= base_pkgs, f"missing core: {sorted(core - base_pkgs)}"
assert (core | full) <= (base_pkgs | full_pkgs), f"missing full: {sorted(full - base_pkgs - full_pkgs)}"
print(f"checked {len(core)} core and {len(full - core)} full packages")
PY
}

@test "mise preset declares universal git settings and leaves heal manual" {
  for key in init.defaultBranch pull.rebase push.autoSetupRemote fetch.prune rebase.autoStash merge.conflictstyle rerere.enabled; do
    grep -q "^${key} = " "$PRESET"
  done
  ! grep -q '^\[bootstrap.macos.launchd.agents.mise-heal\]' "$PRESET" || false
  grep -q -- '--update --upgrade --self-update' "$REPO_ROOT/bin/dotfiles-mise"
  grep -q '^\[bootstrap.hooks\]' "$PRESET"
  grep -q '^pre-dotfiles = ' "$PRESET"
  grep -q '^pre-defaults = ' "$PRESET"
  grep -q '^post-defaults = ' "$PRESET"
}

@test "chezmoi ignores the mise preset directory" {
  grep -qx 'mise' "$REPO_ROOT/.chezmoiignore"
}

@test "lint-mise-preset passes on the real preset and rejects agentbrew-owned paths and MCP config" {
  run bash "$REPO_ROOT/scripts/lint-mise-preset.sh"
  [ "$status" -eq 0 ]

  mkdir -p "$TEST_DIR/preset/hooks"
  for bad in \
    '"~/.claude/settings.json" = { source = "x", mode = "copy" }' \
    '"~/.codex/config.toml" = { source = "x", mode = "copy" }' \
    'path = "{{ config_root }}/.claude/CLAUDE.md"' \
    '"~/.mcp.json" = { source = "x", mode = "copy" }' \
    'command = "cp x ~/Library/Application Support/Claude/claude_desktop_config.json"' \
    '[mcp_servers.memory]'; do
    printf '%s\n' "$bad" > "$TEST_DIR/preset/config.toml"
    run bash "$REPO_ROOT/scripts/lint-mise-preset.sh" "$TEST_DIR/preset"
    [ "$status" -eq 1 ] || { echo "expected lint failure for: $bad"; return 1; }
  done

  printf 'mise dot track ~/.codex\n' > "$TEST_DIR/preset/hooks/bad.sh"
  run bash "$REPO_ROOT/scripts/lint-mise-preset.sh" "$TEST_DIR/preset"
  [ "$status" -eq 1 ]

  printf '# ~/.claude and ~/.codex in comments are fine\n[dotfiles]\n"~/.zshrc" = { source = "../home/zshrc", mode = "symlink" }\n' > "$TEST_DIR/preset/config.toml"
  rm -f "$TEST_DIR/preset/hooks/bad.sh"
  run bash "$REPO_ROOT/scripts/lint-mise-preset.sh" "$TEST_DIR/preset"
  [ "$status" -eq 0 ]
}
