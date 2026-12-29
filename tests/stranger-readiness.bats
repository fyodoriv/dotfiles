#!/usr/bin/env bats
# A new user on someone else's Mac runs `chezmoi init` with the defaults and
# their own git identity. These tests render that user's home and check that
# nothing owner-specific reaches it: no owner identity, no paths that only
# exist on the owner's Macs, and no owner-only jobs or checks by default.
# They also pin that the owner's identity still turns the owner-only parts on.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  # The new user's clone lives at the default dotfiles_dir (~/apps/dotfiles),
  # not at the owner's ~/apps/tooling/dotfiles.
  NEW_HOME="$TEST_DIR/home"
  SRC="$NEW_HOME/apps/dotfiles"
  mkdir -p "$SRC"
  (cd "$REPO" && git ls-files -z | rsync -a --from0 --files-from=- ./ "$SRC/")
  # Uncommitted template edits must count too, so copy the working tree.
  cp "$REPO/.chezmoi.yaml.tmpl" "$SRC/"
}

teardown() { rm -rf "$TEST_DIR"; }

_init_config() {
  local email="$1"
  env -i HOME="$NEW_HOME" PATH="$PATH" XDG_CONFIG_HOME="$NEW_HOME/.config" \
    chezmoi init --source "$SRC" --config-path "$TEST_DIR/cfg.yaml" \
    --prompt --promptDefaults \
    --promptString "Git commit name for work/default identity=Alex Example" \
    --promptString "Git commit email for work/default identity=$email" >/dev/null 2>&1
}

_render_home() {
  mkdir -p "$TEST_DIR/out"
  HOME="$NEW_HOME" chezmoi archive --config "$TEST_DIR/cfg.yaml" --source "$SRC" --format tar 2>/dev/null \
    | tar -x -C "$TEST_DIR/out"
}

@test "new user defaults: core profile, no auto-push sync, not the owner" {
  _init_config alex@example.com
  grep -q '^  profile: "core"' "$TEST_DIR/cfg.yaml"
  grep -q '^  auto_sync: false' "$TEST_DIR/cfg.yaml"
  grep -q '^  owner_machine: false' "$TEST_DIR/cfg.yaml"
  grep -q '^  global_git_hooks: true' "$TEST_DIR/cfg.yaml"
}

@test "owner identity keeps owner_machine on and auto_sync off" {
  _init_config fyodor@sent.com
  grep -q '^  owner_machine: true' "$TEST_DIR/cfg.yaml"
  grep -q '^  auto_sync: false' "$TEST_DIR/cfg.yaml"
}

@test "rendered new-user home has no owner identity" {
  _init_config alex@example.com
  _render_home
  run grep -rIl -i -E 'cbrwizard|fyodor@|Ivanischev' "$TEST_DIR/out"
  [ "$status" -ne 0 ] || { echo "owner identity in: $output"; return 1; }
  # The owner's agent policy (attribution rewrite, PR body rules) stays off.
  git config --file "$TEST_DIR/out/.gitconfig" --bool dotfiles.agentPolicy | grep -qx false
}

@test "legacy config without owner_machine installs the workflow named by the owner layer" {
  _init_config alex@example.com
  sed -i.bak '/^  owner_machine:/d' "$TEST_DIR/cfg.yaml"
  export HOME="$NEW_HOME" XDG_CONFIG_HOME="$NEW_HOME/.config"
  unset DOTFILES_OWNER_MACHINE DOTFILES_OVERLAY_HOOKS
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  cp "$TEST_DIR/cfg.yaml" "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  source "$SRC/lib/agentfile-layers.sh"
  run agentfile_optional_layers "$SRC"
  [ "$status" -eq 0 ]
  [ "$output" = "$SRC/config/agentfile-owner-rules.yaml" ]
  chezmoi execute-template --source "$SRC" < "$SRC/dot_config/agentbrew/hooks-overlay/modify_manifest.yaml.tmpl" > "$TEST_DIR/hooks"
  sh "$TEST_DIR/hooks" </dev/null > "$TEST_DIR/manifest"
  grep -q 'gh-pr-body-requires-docs' "$TEST_DIR/manifest"
  _render_home
  cmp "$SRC/dot_config/agentbrew/owner-rules/workflow.md" "$TEST_DIR/out/.config/agentbrew/owner-rules/workflow.md"
}

@test "rendered new-user home has no owner-rules folder" {
  _init_config alex@example.com
  _render_home
  [ ! -e "$TEST_DIR/out/.config/agentbrew/owner-rules" ] \
    || { echo "guest home has: $(find "$TEST_DIR/out/.config/agentbrew/owner-rules" -type f)"; return 1; }
}

@test "owner render keeps the owner's agent policy on" {
  _init_config fyodor@sent.com
  _render_home
  git config --file "$TEST_DIR/out/.gitconfig" --bool dotfiles.agentPolicy | grep -qx true
}

@test "rendered new-user home uses owner paths only as fallbacks" {
  _init_config alex@example.com
  _render_home
  # Config files (not lifecycle scripts) must not name the owner's layout.
  run grep -rIn 'apps/tooling' "$TEST_DIR/out" --exclude-dir=.chezmoiscripts --exclude=ensure-chrome.sh
  [ "$status" -ne 0 ] || { echo "owner path in config: $output"; return 1; }
  grep -q "$SRC/bin/dotfiles-mas-upgrade" "$TEST_DIR/out/.config/topgrade.toml"
  # Lifecycle scripts may only probe the owner's layout after the real
  # source dir: as a comment, an elif branch, the body of that branch,
  # a probe-list entry, or a ${VAR:-fallback} default.
  local bad
  bad="$(awk '
    FNR == 1 { prev = "" }
    /apps\/tooling/ {
      ok = ($0 ~ /^[[:space:]]*#/) || ($0 ~ /elif /) || (prev ~ /elif /) \
        || ($0 ~ /^[[:space:]]*"\$HOME\/apps\/tooling\/dotfiles" \\$/) \
        || ($0 ~ /:-[^}]*apps\/tooling/)
      if (!ok) print FILENAME ":" FNR ": " $0
    }
    { prev = $0 }' "$TEST_DIR"/out/.chezmoiscripts/*.sh)"
  [ -z "$bad" ] || { echo "owner path used as primary: $bad"; return 1; }
}

@test "global_git_hooks=false drops core.hooksPath" {
  _init_config alex@example.com
  sed -i.bak 's/^  global_git_hooks: true$/  global_git_hooks: false/' "$TEST_DIR/cfg.yaml"
  _render_home
  run grep -q 'hooksPath' "$TEST_DIR/out/.gitconfig"
  [ "$status" -ne 0 ]
}

@test "doctor skips owner-only modules when owner_machine=false" {
  grep -q 'dig "owner_machine" true' "$REPO/bin/dotfiles-doctor"
  grep -q 'OWNER_MACHINE:-true}" = "false"' "$REPO/modules/personal-machine/doctor.sh"
}

# Run the real apply-time agentbrew step with a stub agentbrew whose merge
# concatenates its inputs, then print the merged Agentfile.
_merged_agentfile() {
  _init_config "$1"
  mkdir -p "$NEW_HOME/.config/chezmoi" "$TEST_DIR/bin"
  cp "$TEST_DIR/cfg.yaml" "$NEW_HOME/.config/chezmoi/chezmoi.yaml"
  cat > "$TEST_DIR/bin/agentbrew" <<'STUB'
#!/bin/bash
[ "$1 $2" = "agentfile merge" ] || exit 0
[ "${3:-}" = "--help" ] && { echo "Usage: agentbrew agentfile merge <agentfiles...>"; exit 0; }
shift 2
inputs=()
while [ $# -gt 0 ]; do
  case "$1" in --output) out="$2"; shift 2 ;; *) inputs+=("$1"); shift ;; esac
done
mkdir -p "$(dirname "$out")"
cat "${inputs[@]}" > "$out"
STUB
  chmod +x "$TEST_DIR/bin/agentbrew"
  env -i HOME="$NEW_HOME" PATH="$TEST_DIR/bin:$(dirname "$(command -v chezmoi)"):/usr/bin:/bin" \
    CHEZMOI_SOURCE_DIR="$SRC" bash "$SRC/.chezmoiscripts/run_after_agentbrew-sync.sh" >/dev/null 2>&1
  cat "$NEW_HOME/.config/agentbrew/Agentfile.yaml"
}

OWNER_RULE_PATTERN='Needed from you|memory_bootstrap_profile|memory_search|memory_commit_session|get_bootstrap_profile|commit_session_legacy|search memory|Augment|Windsurf|Devin|Approved-family|approved repo families|owner-rules/workflow\.md'
OWNER_RULES_POINTER='.config/agentbrew/owner-rules/workflow.md'

_pending_footer_export() {
  cp "$REPO/Agentfile.yaml" "$SRC/"
  cp -R "$REPO/config/." "$SRC/config/"
  cp "$REPO/.chezmoiscripts/run_after_agentbrew-sync.sh" "$SRC/.chezmoiscripts/"
  _merged_agentfile "$1"
}

# The owner's merged Agentfile holds only a pointer to the owner-rules file;
# the footer, judge, and memory text live in that file (#1003). Print the
# merged Agentfile, then the file as the owner's rendered home deploys it.
# Naming both source paths also lets bin/bats-affected select this file when
# either one changes.
_owner_rules_export() {
  local merged deployed="$TEST_DIR/out/.config/agentbrew/owner-rules/workflow.md"
  grep -qF "$OWNER_RULES_POINTER" "$REPO/config/agentfile-owner-rules.yaml" \
    || { echo "owner layer lacks: $OWNER_RULES_POINTER"; return 1; }
  merged="$(_pending_footer_export fyodor@sent.com)" || return 1
  [[ "$merged" == *"$OWNER_RULES_POINTER"* ]] || { echo "owner Agentfile lacks: $OWNER_RULES_POINTER"; return 1; }
  # The stub merge concatenates the layers, so its file repeats `rules:`.
  # The brew template parses that file, and chezmoi archive would fail.
  rm -f "$NEW_HOME/.config/agentbrew/Agentfile.yaml"
  _render_home
  [ -f "$deployed" ] || { echo "owner home render did not deploy: $deployed"; return 1; }
  cmp -s "$REPO/dot_config/agentbrew/owner-rules/workflow.md" "$deployed" \
    || { echo "deployed owner rules differ from source: $deployed"; return 1; }
  printf '%s\n' "$merged"
  cmp -s "$REPO/dot_config/agentbrew/owner-rules/status-lines.md" "${deployed%/*}/status-lines.md" \
    || { echo "owner status checklist missing or changed"; return 1; }
  cat "$deployed" "${deployed%/*}/status-lines.md"
}

@test "pending footer C2 owner selection exports the ordered footer contract" {
  run _owner_rules_export
  [ "$status" -eq 0 ]
  [[ "$output" == *"lifecycle scope"* ]]
  [[ "$output" == *"Right before the Needed-from-you line"* ]]
  [[ "$output" == *"**Follow-ups:**"* ]]
  [[ "$output" == *"**Waiting on:**"* ]]
  [[ "$output" == *"**Needed from you:**"* ]]
}

@test "pending footer C3 guest selection excludes both personal footer rules" {
  local merged
  run _pending_footer_export alex@example.com
  [ "$status" -eq 0 ]
  [[ "$output" == *"lifecycle scope"* ]]
  merged="$output"
  run grep -E '\*\*(Pending|Waiting on|Follow-ups|Needed from you):\*\*' <<<"$merged"
  [ "$status" -eq 1 ]
}

@test "pending footer C5 owner export covers each registered open-work category" {
  local merged category
  run _owner_rules_export
  [ "$status" -eq 0 ]
  merged="$output"
  [[ "$merged" == *"**Waiting on:**"* ]]
  for category in 'CI' 'background jobs' 'linked (chats|sessions)' 'unfinished steps' 'cleanup' 'follow-ups'; do
    grep -Ei "$category" <<<"$merged" >/dev/null
  done
}

@test "pending footer C6 owner export requires live verification and explicit unknowns" {
  local merged
  run _owner_rules_export
  [ "$status" -eq 0 ]
  merged="$output"
  [[ "$merged" == *"**Waiting on:**"* ]]
  grep -Ei 'each (item|one)' <<<"$merged" >/dev/null
  grep -Ei 'check.*live|live.*check' <<<"$merged" >/dev/null
  grep -Ei 'never.*memory|not.*memory' <<<"$merged" >/dev/null
  grep -Ei 'unknown' <<<"$merged" >/dev/null
}

@test "pending footer C7 owner export permits independent nothing forms" {
  run _owner_rules_export
  [ "$status" -eq 0 ]
  [[ "$output" == *"**Follow-ups:** nothing"* ]]
  [[ "$output" == *"**Waiting on:** nothing"* ]]
  [[ "$output" == *"**Needed from you:** nothing"* ]]
  grep -Ei '(lines|forms).*independent|independent.*(lines|forms)' <<<"$output" >/dev/null
}

@test "pending footer C9 owner export keeps follow-ups out of Waiting on and judges both" {
  local merged
  run _owner_rules_export
  [ "$status" -eq 0 ]
  merged="$output"
  grep -Fq 'Never list a follow-up here.' <<<"$merged"
  grep -Ei 'running or queued' <<<"$merged" >/dev/null
  grep -Ei 'merged PR.*idle session|idle session' <<<"$merged" >/dev/null
  grep -Fq 'When Waiting on lists anything, the same judge also checks' <<<"$merged"
}

@test "pending footer C10 owner export makes every Waiting-on item name its check and next time" {
  local merged
  run _owner_rules_export
  [ "$status" -eq 0 ]
  merged="$output"
  grep -Fq 'check: <which check>;' <<<"$merged"
  grep -Fq 'next: <HH:MM TZ>' <<<"$merged"
  grep -Fq 'names the exact check that watches it' <<<"$merged"
  grep -Fq 'the deadline by' <<<"$merged"
  grep -Fq 'which that check reports back to this session, as a local clock time' <<<"$merged"
  grep -Fq "watcher's own hard timeout or wake time" <<<"$merged"
  grep -Fq 'goes stale within a minute' <<<"$merged"
  grep -Fq 're-arm the watcher with a new deadline.' <<<"$merged"
  grep -Fq 'Explain the watcher in plain words, not only its command: what it' <<<"$merged"
  grep -Fq 'checks, how often, what makes it report early, and what happens at the' <<<"$merged"
  grep -Fq 'wakes me as soon as all checks' <<<"$merged"
  grep -Fq 'when it gives up and wakes me even' <<<"$merged"
  grep -Fq 'An item with no watching' <<<"$merged"
  grep -Fq 'start a watcher with a timeout, or move the item' <<<"$merged"
  grep -Fq 'lacks its check or its next' <<<"$merged"
  grep -Fq 'already in the past' <<<"$merged"
}

@test "base Agentfile.yaml rules carry no owner-only lines" {
  run grep -nE "$OWNER_RULE_PATTERN" "$REPO/Agentfile.yaml"
  [ "$status" -ne 0 ] || { echo "owner-only rule in Agentfile.yaml: $output"; return 1; }
}

@test "new user's merged agentbrew Agentfile has general rules but no owner-only lines" {
  cp "$REPO/Agentfile.yaml" "$SRC/"
  [ -d "$REPO/config" ] && cp -R "$REPO/config/." "$SRC/config/"
  cp "$REPO/.chezmoiscripts/run_after_agentbrew-sync.sh" "$SRC/.chezmoiscripts/"
  run _merged_agentfile alex@example.com
  [[ "$output" == *"lifecycle scope"* ]] || { echo "general rules missing: $output"; return 1; }
  run grep -E "$OWNER_RULE_PATTERN" <<<"$output"
  [ "$status" -ne 0 ] || { echo "owner-only rule reached a new user: $output"; return 1; }
}

@test "owner's merged Agentfile and owner-rules file keep every owner-only line" {
  run _owner_rules_export
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for want in 'Needed from you' memory_bootstrap_profile memory_search memory_commit_session 'search memory' \
      Augment Windsurf Approved-family 'approved repo families' 'lifecycle scope' \
      'Before the Needed-from-you line asks for anything'; do
    [[ "$output" == *"$want"* ]] || { echo "owner Agentfile lacks: $want"; return 1; }
  done
}
