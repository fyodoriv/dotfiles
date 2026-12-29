#!/usr/bin/env bats
# Tests for bin/dotfiles-upgrade — software upgrade orchestration.
#
# Post PR #126 the script is a thin wrapper around `topgrade` (the canonical
# GET-don't-IMPLEMENT unified upgrader). These tests pin the wrapper's
# value-add: lock acquisition, grind-active safety, logging, notification,
# bottle re-signing — NOT topgrade's per-manager upgrade logic, which is
# tested upstream and configured via dot_config/topgrade.toml.tmpl.

load test_helper

SCRIPT="$BATS_TEST_DIRNAME/../bin/dotfiles-upgrade"

# Build all the command stubs ONCE per file, into BATS_FILE_TMPDIR.
# Each test then sets PATH to point at the stubs (no per-test cat>+chmod).
setup_file() {
  export FILE_TMPDIR="$BATS_FILE_TMPDIR"
  local stub_bin="$FILE_TMPDIR/stub-bin"
  mkdir -p "$stub_bin"

  # topgrade — succeeds quietly. Wrapper passes it `--no-tmux --yes` plus
  # optionally `--dry-run`; the stub doesn't care about the arg shape, it
  # just emits a sentinel line so output assertions can grep for it.
  cat > "$stub_bin/topgrade" <<'STUB'
#!/bin/bash
if [ "${1:-}" = --help ]; then
  printf '%s\n' "${TOPGRADE_STUB_HELP---disable microsoft_office --no-ask-retry}"
  exit 0
fi
echo "[topgrade-stub] would run upgrades"
echo "[topgrade-stub] skip breaking changes: ${TOPGRADE_SKIP_BRKC_NOTIFY:-unset}"
printf "[topgrade-stub] args: %s\n" "$*"
case " $* " in
  *" --dry-run "*) echo "[topgrade-stub] --dry-run passed" ;;
esac
exit "${TOPGRADE_STUB_RC:-0}"
STUB

  # pgrep — reports no active grind/devin sessions
  cat > "$stub_bin/pgrep" <<'STUB'
#!/bin/bash
exit 1
STUB

  # osascript (notify) — silent no-op
  cat > "$stub_bin/osascript" <<'STUB'
#!/bin/bash
exit 0
STUB

  # sudo — `sudo -n true` succeeds unless SUDO_STUB_RC says otherwise, so
  # the host's real sudo never decides a test (#919).
  cat > "$stub_bin/sudo" <<'STUB'
#!/bin/bash
exit "${SUDO_STUB_RC:-0}"
STUB

  # date — pass through to the real one (the wrapper uses `date '+%s'`).
  # We DON'T stub it; just chmod the stubs that exist.
  chmod +x "$stub_bin"/*
}

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_BIN="$TEST_DIR/bin"
  mkdir -p "$TEST_HOME/.local/share/dotfiles/logs" "$TEST_BIN"
  export HOME="$TEST_HOME"
  # Keep the post-upgrade signing pass out of the host's Homebrew Cellar.
  export DOTFILES_BREW_BOTTLE_AUDIT_PREFIXES="$TEST_HOME/Cellar"
  export DOTFILES_DIR="$BATS_TEST_DIRNAME/.."

  # Fast copy of the prebuilt stubs.
  cp -r "$FILE_TMPDIR/stub-bin/." "$TEST_BIN/"

  # Put stubs first on PATH so they shadow real commands. /usr/bin needed
  # for date, tee, tail, mkdir, etc.
  export PATH="$TEST_BIN:/usr/bin:/bin"
}

teardown() {
  rm -rf "$TEST_DIR"
}

# ── Static checks ────────────────────────────────────────────────────

@test "dotfiles-upgrade exists and is executable" {
  [ -f "$SCRIPT" ]
  [ -x "$SCRIPT" ]
}

@test "dotfiles-upgrade has correct shebang" {
  head -1 "$SCRIPT" | grep -q '#!/bin/bash'
}

@test "dotfiles-upgrade uses strict mode" {
  grep -q 'set -euo pipefail' "$SCRIPT"
}

@test "dotfiles-upgrade sources colors.sh" {
  grep -q 'source.*lib/colors.sh' "$SCRIPT"
}

@test "dotfiles-upgrade sources stats.sh" {
  grep -q 'source.*lib/stats.sh' "$SCRIPT"
}

@test "dotfiles-upgrade sources lock.sh" {
  grep -q 'source.*lib/lock.sh' "$SCRIPT"
}

@test "dotfiles-upgrade delegates to topgrade" {
  # The wrapper's job is to call topgrade — not to reimplement upgrade logic.
  # Catching a regression where someone replaces the wrapper with a
  # hand-rolled version (the 239-line predecessor) would be a "GET don't
  # IMPLEMENT" violation. Pin the dependency.
  grep -q '^_runner=(topgrade)' "$SCRIPT"
}

# ── Help ─────────────────────────────────────────────────────────────

@test "--help shows usage and exits 0" {
  run "$SCRIPT" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "--help mentions --dry-run" {
  run "$SCRIPT" --help
  [[ "$output" == *"dry-run"* ]]
}

@test "--help describes topgrade integration" {
  # Help text should tell operators where to configure topgrade.
  run "$SCRIPT" --help
  [[ "$output" == *"topgrade"* ]]
}

# ── Dry run ──────────────────────────────────────────────────────────

@test "headless upgrade skips the major-release prompt and logs release notes" {
  unset TOPGRADE_SKIP_BRKC_NOTIFY
  run "$SCRIPT" --dry-run </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] skip breaking changes: true"* ]]
  grep -Fq 'https://github.com/topgrade-rs/topgrade/releases' "$TEST_HOME/.local/share/dotfiles/logs/dotfiles-upgrade.log"
}

@test "--dry-run exits 0 with topgrade available" {
  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
}

@test "--dry-run does not create last-upgrade or record stats" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_HOME/stats.jsonl"
  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [ ! -f "$TEST_HOME/.local/share/dotfiles/last-upgrade" ]
  [ ! -f "$DOTFILES_STATS_FILE" ]
}

@test "--dry-run passes --dry-run flag to topgrade" {
  run "$SCRIPT" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *"--dry-run passed"* ]]
}

@test "blocked Node publisher skips topgrade entirely" {
  mkdir -p "$TEST_HOME/.local/state/dotfiles"
  touch "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"

  run "$SCRIPT"

  [ "$status" -eq 0 ]
  [[ "$output" == *"Software upgrade skipped"* ]]
  [[ "$output" != *"[topgrade-stub] would run upgrades"* ]]
}

# ── Interactive sessions ─────────────────────────────────────────────

@test "does NOT skip on an interactive dvb (devin --permission-mode) session" {
  # Operator is at the keyboard with a `dvb` session open. They invoked
  # `dotfiles upgrade` themselves — skipping would be backwards.
  # PR #129 dropped the devin check; the safety now only triggers on
  # actual autonomous loops.
  cat > "$TEST_BIN/pgrep" <<'STUB'
#!/bin/bash
# Simulate a legacy `caffeinate -ms devin --permission-mode dangerous --`
# process from the 2026-05-29 reproducer in the operator's shell.
[[ "$*" == *"devin"* ]] && exit 0
exit 1
STUB
  chmod +x "$TEST_BIN/pgrep"

  run "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [[ "$output" != *"Skipping upgrade"* ]]
  # Sanity: the wrapper ran topgrade rather than aborting
  [[ "$output" == *"[topgrade-stub] would run upgrades"* ]]
}

# ── topgrade-missing handling ────────────────────────────────────────

@test "exits non-zero with friendly hint when topgrade missing" {
  rm "$TEST_BIN/topgrade"
  # Restrict PATH so the system topgrade (if installed) doesn't get picked up.
  PATH="$TEST_BIN:/usr/bin:/bin" run "$SCRIPT"
  [ "$status" -eq 1 ]
  [[ "$output" == *"topgrade not installed"* ]]
  [[ "$output" == *"dotfiles apply"* ]]
  [[ "$output" == *"Weekly upgrades require Topgrade. Install it before enabling this job"* ]]
  [[ "$output" == *"brew install topgrade"* ]]
  [[ "$output" == *"On the full profile"* ]]
}

# ── Full run ─────────────────────────────────────────────────────────

@test "successful upgrade creates last-upgrade and records success" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_HOME/stats.jsonl"
  run "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [ -s "$TEST_HOME/.local/share/dotfiles/last-upgrade" ]
  grep -q '"task":"upgrade".*"ok":true' "$DOTFILES_STATS_FILE"
}

@test "failed upgrade preserves last-upgrade and records one failure" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_HOME/stats.jsonl"
  export TOPGRADE_STUB_RC=7
  local stamp="$TEST_HOME/.local/share/dotfiles/last-upgrade"
  echo 1234567890 > "$stamp"

  run "$SCRIPT" --yes
  [ "$status" -eq 7 ]
  [ "$(cat "$stamp")" = 1234567890 ]
  [ "$(wc -l < "$DOTFILES_STATS_FILE")" -eq 1 ]
  grep -q '"task":"upgrade".*"ok":false' "$DOTFILES_STATS_FILE"
}

@test "a failed upgrade still runs the three repairs and keeps its status (#1699)" {
  # The script finds the repairs next to itself, so it runs from a copy.
  local tree="$TEST_DIR/tree" name
  mkdir -p "$tree/bin"
  cp "$SCRIPT" "$tree/bin/"
  ln -s "$BATS_TEST_DIRNAME/../lib" "$tree/lib"
  for name in adhoc-sign-bottles adhoc-sign-uv-pythons link-jq-shim; do
    printf '#!/bin/bash\necho "repair %s"\n' "$name" > "$tree/bin/dotfiles-$name"
    chmod +x "$tree/bin/dotfiles-$name"
  done
  export TOPGRADE_STUB_RC=7

  run "$tree/bin/dotfiles-upgrade" --yes
  [ "$status" -eq 7 ]
  [[ "$output" == *"repair adhoc-sign-bottles"* ]]
  [[ "$output" == *"repair adhoc-sign-uv-pythons"* ]]
  [[ "$output" == *"repair link-jq-shim"* ]]

  run "$tree/bin/dotfiles-upgrade" --dry-run
  [[ "$output" != *"repair "* ]]
}

@test "full run creates log file" {
  run "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [ -f "$TEST_HOME/.local/share/dotfiles/logs/dotfiles-upgrade.log" ]
}

@test "full run invokes topgrade" {
  run "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] would run upgrades"* ]]
}

@test "full run shows upgrade complete summary" {
  run "$SCRIPT" --yes
  [ "$status" -eq 0 ]
  [[ "$output" == *"Upgrade complete"* ]]
}

# ── Log management ───────────────────────────────────────────────────

@test "log file is trimmed to 1000 lines" {
  # topgrade is verbose enough that the prior 500-line cap was rotating
  # mid-run and dropping the actual upgrade summary. New cap is 1000.
  grep -q 'tail -1000' "$SCRIPT"
}

# ── Bottle re-signing (endpoint agent) ───────────────────────────────

@test "topgrade.toml runs bottle re-signing post-upgrade (endpoint agent)" {
  # `brew upgrade` (invoked by topgrade's brew_formula + brew_cask steps)
  # installs new bottles unsigned; endpoint agent fires an policy dialog on
  # every spawn of an unsigned bottle, so an upgrade would silently
  # reintroduce the dialogs the arm64 migration removed. Post PR #128
  # the re-signing helper is invoked from topgrade's [post_commands]
  # block (not bin/dotfiles-upgrade) — same coverage, plus direct
  # `topgrade` runs also get the safety. See AGENTS.md rule #10.
  local cfg="$BATS_TEST_DIRNAME/../dot_config/topgrade.toml.tmpl"
  [ -f "$cfg" ]
  grep -q '\[post_commands\]' "$cfg"
  grep -q 'dotfiles-adhoc-sign-bottles' "$cfg"
}

@test "topgrade.toml runs dev-cache cleanup post-upgrade" {
  # PR #128 deleted the standalone com.dotfiles.cleanup LaunchAgent and
  # moved its dotfiles-specific cleanups (gradle, /tmp/node_modules,
  # ~/Library/Caches) into topgrade's [post_commands] so they fire
  # after the upgrade has downloaded new artifacts (correct ordering:
  # download new → purge old). brew/npm/yarn cache pruning comes from
  # topgrade's own `--cleanup` flag passed by the wrapper.
  local cfg="$BATS_TEST_DIRNAME/../dot_config/topgrade.toml.tmpl"
  grep -q "bin/cleanup" "$cfg"
}

@test "wrapper passes --cleanup to topgrade" {
  # Replaces the brew/npm/yarn cache pruning the standalone
  # com.dotfiles.cleanup LaunchAgent used to do. Topgrade's --cleanup
  # flag covers those managers; the dotfiles-specific cleanups run
  # via [post_commands] (see test above).
  grep -q -- '--cleanup' "$SCRIPT"
}

# ── OpenCode step leaves the managed zshrc alone (#260) ──────────────
# topgrade's OpenCode step runs `opencode upgrade`, which re-runs the
# OpenCode install script. That script appends `# opencode` and an
# `export PATH=<home>/.opencode/bin:$PATH` line to ${ZDOTDIR:-$HOME}/.zshrc
# unless ~/.opencode/bin is already on PATH. ~/.zshrc links to the tracked
# home/zshrc, so the append dirties the repo. This topgrade stub copies the
# install script's rule (its add_to_path block), so no real upgrade runs.
_opencode_installer_stub() {
  cat > "$TEST_BIN/topgrade" <<'STUB'
#!/bin/bash
install_dir="$HOME/.opencode/bin"
if [[ ":$PATH:" != *":$install_dir:"* ]]; then
  printf '\n# opencode\nexport PATH=%s:$PATH\n' "$install_dir" >> "${ZDOTDIR:-$HOME}/.zshrc"
fi
echo "[topgrade-stub] PATH=$PATH"
STUB
  chmod +x "$TEST_BIN/topgrade"
  mkdir -p "$TEST_DIR/repo/home"
  printf '# managed zshrc\n' > "$TEST_DIR/repo/home/zshrc"
  ln -s "$TEST_DIR/repo/home/zshrc" "$TEST_HOME/.zshrc"
}

@test "OpenCode upgrade step does not edit the managed zshrc" {
  _opencode_installer_stub
  mkdir -p "$TEST_HOME/.opencode/bin"

  run "$SCRIPT" --yes

  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_DIR/repo/home/zshrc")" = "# managed zshrc" ]
}

@test "wrapper adds ~/.opencode/bin to PATH only when it exists" {
  _opencode_installer_stub

  run "$SCRIPT" --yes

  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] PATH="* ]]
  [[ "$output" != *".opencode/bin"* ]]
}

@test "without a terminal and without --yes it refuses before topgrade runs" {
  run "$SCRIPT" < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"--yes"* ]]
  [[ "$output" != *"[topgrade-stub]"* ]]
  [ ! -f "$TEST_HOME/.local/share/dotfiles/last-upgrade" ]
}

@test "--node asks too, and --dry-run needs no yes" {
  run "$SCRIPT" --node 24 < /dev/null
  [ "$status" -eq 2 ]
  run "$SCRIPT" --dry-run < /dev/null
  [ "$status" -eq 0 ]
}

@test "the weekly LaunchAgent passes --yes: auto_upgrade is the owner's yes" {
  local plist="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.dotfiles-upgrade.plist.tmpl"
  grep -A1 'bin/dotfiles-upgrade</string>' "$plist" | grep -q '<string>--yes</string>'
}

@test "--yes --help prints the help and upgrades nothing" {
  run "$SCRIPT" --yes --help < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage:"* ]]
  [[ "$output" != *"[topgrade-stub]"* ]]
  [ ! -f "$TEST_HOME/.local/share/dotfiles/last-upgrade" ]
}

# ── updates-landed record (#301 follow-up) ──────────────────────────────
# A brew stub whose `list --versions` reads a file; the topgrade stub can
# move a version during the run.
nudge_stubs() {
  printf 'foo 1.0\nbar 2.0\n' > "$TEST_DIR/formulae"
  : > "$TEST_DIR/casks"
  cat > "$TEST_BIN/brew" <<EOF2
#!/bin/bash
case "\$*" in
  "list --formula --versions") cat "$TEST_DIR/formulae" ;;
  "list --cask --versions") cat "$TEST_DIR/casks" ;;
esac
exit 0
EOF2
  cat > "$TEST_BIN/topgrade" <<EOF2
#!/bin/bash
[ "\${1:-}" != --help ] || exit 0
[ -z "\${MOVE_VERSION:-}" ] || printf 'foo 1.1\nbar 2.0\nnew 0.1\n' > "$TEST_DIR/formulae"
exit 0
EOF2
  chmod +x "$TEST_BIN/brew" "$TEST_BIN/topgrade"
  RECORD="$HOME/.local/state/dotfiles/updates-landed.tsv"
}

@test "an upgrade that changed nothing records nothing, so the nudge stays quiet" {
  nudge_stubs
  run "$SCRIPT" --yes
  echo "$output"
  [ "$status" -eq 0 ]
  [ ! -s "$RECORD" ]
}

@test "an upgrade that moved package versions records a short summary of them" {
  nudge_stubs
  MOVE_VERSION=1 run "$SCRIPT" --yes
  echo "$output"
  [ "$status" -eq 0 ]
  cat "$RECORD"
  grep -q $'\tdotfiles-upgrade\t2 Homebrew package(s): foo 1.0 → 1.1, new 0.1 (new)' "$RECORD"
}

# ── Headless cask upgrades without sudo (#919) ──────────────────────
# A headless run must not wait on a sudo password: Homebrew gets
# HOMEBREW_NO_SUDO=1, and each cask still outdated is named.
no_sudo_stubs() {
  cat > "$TEST_BIN/topgrade" <<'STUB'
#!/bin/bash
echo "[topgrade-stub] HOMEBREW_NO_SUDO=${HOMEBREW_NO_SUDO:-unset}"
STUB
  cat > "$TEST_BIN/brew" <<'STUB'
#!/bin/bash
case "$*" in
  "outdated --cask --greedy --quiet") printf 'visual-studio-code\nslack\n' ;;
esac
exit 0
STUB
  chmod +x "$TEST_BIN/topgrade" "$TEST_BIN/brew"
}

@test "headless run without cached sudo runs Homebrew without sudo and names each skipped cask" {
  no_sudo_stubs
  unset HOMEBREW_NO_SUDO
  SUDO_STUB_RC=1 run "$SCRIPT" --yes < /dev/null
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] HOMEBREW_NO_SUDO=1"* ]]
  [[ "$output" == *'Skipped cask visual-studio-code: not upgraded without sudo. Run `dotfiles update` in a terminal.'* ]]
  [[ "$output" == *'Skipped cask slack: not upgraded without sudo. Run `dotfiles update` in a terminal.'* ]]
  grep -Fq 'Skipped cask slack' "$TEST_HOME/.local/share/dotfiles/logs/dotfiles-upgrade.log"
}

@test "headless run with cached sudo keeps Homebrew's sudo and lists no cask" {
  no_sudo_stubs
  unset HOMEBREW_NO_SUDO
  SUDO_STUB_RC=0 run "$SCRIPT" --yes < /dev/null
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] HOMEBREW_NO_SUDO=unset"* ]]
  [[ "$output" != *"Skipped cask"* ]]
}

@test "--dry-run never checks sudo or lists casks" {
  no_sudo_stubs
  unset HOMEBREW_NO_SUDO
  SUDO_STUB_RC=1 run "$SCRIPT" --dry-run < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"[topgrade-stub] HOMEBREW_NO_SUDO=unset"* ]]
  [[ "$output" != *"Skipped cask"* ]]
}

@test "headless dry run previews the Office skip" {
  run "$SCRIPT" --dry-run </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skipping Microsoft Office"* ]]
  [[ "$output" == *"--disable microsoft_office"* ]]
}

@test "headless upgrade kills a silent step and continues to the next step" {
  export DOTFILES_UPGRADE_IDLE_SECONDS=1
  export STALLED_CHILD="$TEST_DIR/stalled-child"
  cat > "$TEST_BIN/topgrade" <<'STUB'
#!/bin/bash
[ "${1:-}" != --help ] || exit 0
printf '―― 10:15:44 - Brew - Formula ――\n'
bash -c 'trap "" TERM; echo "$$" > "$STALLED_CHILD"; exec sleep 12' &
wait "$!" || true
printf '―― 10:16:00 - Next step ――\n'
printf 'later upgrade ran\n'
STUB
  run "$SCRIPT" --yes </dev/null
  [ "$status" -eq 124 ]
  [[ "$output" == *"Brew - Formula stalled after 1s without output"* ]]
  [[ "$output" == *"later upgrade ran"* ]]
  [ "$(grep -Fc 'Brew - Formula stalled after 1s without output' "$TEST_HOME/.local/share/dotfiles/logs/dotfiles-upgrade.log")" -eq 1 ]
  ! kill -0 "$(cat "$STALLED_CHILD")" 2>/dev/null || false
  [ ! -f "$TEST_HOME/.local/share/dotfiles/last-upgrade" ]
}

@test "headless upgrade counts progress without a newline as output" {
  export DOTFILES_UPGRADE_IDLE_SECONDS=2
  cat > "$TEST_BIN/topgrade" <<'STUB'
#!/bin/bash
[ "${1:-}" != --help ] || exit 0
printf '―― 10:15:44 - Brew - Formula ――\n'
for tick in 1 2 3 4 5; do
  printf '.'
  sleep 0.5
done
printf '\ncompleted\n'
STUB
  run "$SCRIPT" --yes </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"....."* ]]
  [[ "$output" == *"completed"* ]]
  [[ "$output" != *"stalled"* ]]
}

@test "headless upgrade works with Topgrade versions without the Office step" {
  export TOPGRADE_STUB_HELP='--disable brew_formula'
  run "$SCRIPT" --dry-run </dev/null
  [ "$status" -eq 0 ]
  [[ "$output" != *"Skipping Microsoft Office"* ]]
  [[ "$output" != *"--disable microsoft_office"* ]]
}
