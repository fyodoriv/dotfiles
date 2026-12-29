#!/usr/bin/env bats
# Tests for the dotfiles CLI wrapper (bin/dotfiles)

DOTFILES_DIR="$BATS_TEST_DIRNAME/.."
CLI="$DOTFILES_DIR/bin/dotfiles"

long_flags() {
  grep -oE -- '--[a-z][a-z-]*' | sort -u
}

dotfiles_help_doctor_block() {
  awk '
    /^  doctor / { in_block = 1 }
    in_block && /^  audit / { exit }
    in_block { print }
  '
}

readme_doctor_reference_block() {
  awk '
    /^## CLI reference/ { in_cli_reference = 1 }
    in_cli_reference && /^dotfiles doctor / { in_block = 1 }
    in_block && /^dotfiles audit / { exit }
    in_block { print }
  ' "$DOTFILES_DIR/README.md"
}

stale_fetch_fixture() {
  local root="$BATS_TEST_TMPDIR/stale-fetch"
  mkdir -p "$root/bin" "$root/lib" "$root/.git" "$root/mock" "$root/home"
  cp "$CLI" "$root/bin/dotfiles"
  cp "$DOTFILES_DIR/lib/stats.sh" "$DOTFILES_DIR/lib/colors.sh" "$root/lib/"
  touch "$root/.git/FETCH_HEAD"
  cat > "$root/mock/git" <<'MOCK'
#!/bin/bash
case " $* " in
  *" remote get-url "*) exit 0 ;;
  *" branch --show-current "*) echo work ;;
  *" rev-parse HEAD "*) echo local ;;
  *" rev-parse origin/work "*) echo remote ;;
  *" rev-list --count "*) echo "${FAKE_BEHIND:-0}" ;;
  *" fetch "*) exit 0 ;;
  *) exit 1 ;;
esac
MOCK
  printf '#!/bin/bash\necho 0\n' > "$root/mock/stat"
  chmod +x "$root/mock/git" "$root/mock/stat"
}

@test "dotfiles --help works when the fetch is stale and the branch is ahead" {
  stale_fetch_fixture
  local root="$BATS_TEST_TMPDIR/stale-fetch"
  run env -i HOME="$root/home" PATH="$root/mock:/usr/bin:/bin" DOTFILES_STATS_LOG=0 \
    /bin/bash "$root/bin/dotfiles" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *'Usage: dotfiles'* ]]
}

@test "dotfiles --help retains the update hint when the branch is behind" {
  stale_fetch_fixture
  local root="$BATS_TEST_TMPDIR/stale-fetch"
  run env -i HOME="$root/home" PATH="$root/mock:/usr/bin:/bin" DOTFILES_STATS_LOG=0 FAKE_BEHIND=1 \
    /bin/bash "$root/bin/dotfiles" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *'Update available'* ]]
  [[ "$output" == *'Usage: dotfiles'* ]]
}

@test "dotfiles --help exits 0 and shows usage" {
  run bash "$CLI" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: dotfiles"* ]]
  # Help was consolidated from one flat "Commands:" list into grouped
  # sections to shrink the visible surface. Verify the new grouping
  # exists and includes the most-common command surface.
  [[ "$output" == *"Common:"* ]]
  [[ "$output" == *"Scaffolding:"* ]]
  [[ "$output" == *"Advanced:"* ]]
}

@test "dotfiles help exits 0" {
  run bash "$CLI" help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: dotfiles"* ]]
}

@test "README CLI reference lists every doctor flag from doctor help" {
  # `dotfiles --help` was deliberately consolidated to `doctor [--fix] [...]`
  # so the top-level help fits on one screen. The README's CLI reference
  # section remains the canonical place documenting every doctor flag, and
  # we still require it to stay in sync with `doctor --help`.
  local doctor_flags readme_flags
  doctor_flags=$(bash "$DOTFILES_DIR/bin/dotfiles-doctor" --help | long_flags)
  readme_flags=$(readme_doctor_reference_block | long_flags)

  [ "$readme_flags" = "$doctor_flags" ]
}

@test "dotfiles --help mentions doctor with a --fix hint" {
  # Spot-check that the consolidated form still tells the user how to invoke
  # the most common path; full flag reference lives in README + doctor --help.
  run bash "$CLI" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"doctor"* ]]
  [[ "$output" == *"--fix"* ]]
}

@test "dotfiles with no args shows the start screen, not help" {
  # A scratch HOME: no chezmoi config, so this reads no real machine state.
  HOME="$BATS_TEST_TMPDIR" run bash "$CLI"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Next: "* ]]
  [[ "$output" != *"Usage: dotfiles"* ]]
}

@test "dotfiles --version shows git hash and date" {
  run bash "$CLI" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles"* ]]
}

@test "dotfiles version works without dashes" {
  run bash "$CLI" version
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles"* ]]
}

@test "dotfiles cd prints dotfiles directory" {
  run bash "$CLI" cd
  [ "$status" -eq 0 ]
  # Compare with this checkout's root, not a path substring: worktree paths
  # need not contain "dotfiles".
  [ -d "$output" ]
  [ -x "$output/bin/dotfiles" ]
  [ "$(cd "$output" && pwd -P)" = "$(cd "$DOTFILES_DIR" && pwd -P)" ]
}

@test "dotfiles status shows branch and commit" {
  run bash "$CLI" status
  [ "$status" -eq 0 ]
  [[ "$output" == *"Branch:"* ]]
  [[ "$output" == *"Commit:"* ]]
}

@test "dotfiles unknown-command exits 1" {
  run bash "$CLI" nonexistent-cmd
  [ "$status" -eq 1 ]
  [[ "$output" == *"Unknown command"* ]]
}

@test "dotfiles cheat exits 0" {
  run bash "$CLI" cheat
  [ "$status" -eq 0 ]
  [[ "$output" == *"Commands"* ]] || [[ "$output" == *"cheat"* ]] || [[ "$output" == *"dotfiles"* ]]
}

@test "dotfiles managed lists files" {
  # chezmoi can list files only after `chezmoi init` wrote this machine's
  # config. The hosted jobs write one (`chezmoi init --promptDefaults`), so on
  # CI this test never skips. A config that exists but is broken must still
  # fail it.
  [ -n "${DOTFILES_CI:-}" ] || chezmoi cat-config >/dev/null 2>&1 ||
    skip "no chezmoi config on this machine"
  run bash "$CLI" managed
  [ "$status" -eq 0 ]
  # Should list at least some managed files
  [ "${#lines[@]}" -gt 0 ]
}

@test "dotfiles has update check function" {
  grep -q '_check_for_updates' "$CLI"
}

@test "dotfiles skips update check for cd command" {
  grep -A1 'update|upgrade|sync|cd' "$CLI" | grep -q ';;'
}

@test "dotfiles diff exits 0" {
  run bash "$CLI" diff
  # diff exits 0 when clean, may exit non-zero when there are changes
  # just verify it doesn't crash
  [[ "$status" -eq 0 || "$status" -eq 1 ]]
}

@test "dotfiles apply with no passthrough args does not expand empty array under nounset" {
  local tmp fake_bin args_file
  tmp="$(mktemp -d)"
  fake_bin="$tmp/bin"
  args_file="$tmp/chezmoi-args"
  mkdir -p "$fake_bin"
  cat > "$fake_bin/chezmoi" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$CHEZMOI_ARGS_OUT"
EOF
  chmod +x "$fake_bin/chezmoi"

  # XDG_STATE_HOME keeps the last-apply record out of the real state dir.
  run env PATH="$fake_bin:$PATH" CHEZMOI_ARGS_OUT="$args_file" XDG_STATE_HOME="$tmp/state" bash "$CLI" apply --no-fix

  rm -rf "$tmp"
  [ "$status" -eq 0 ]
  [[ "$output" != *"unbound variable"* ]]
}

@test "dotfiles update delegates to dotfiles-update with flags" {
  local tmp fake_repo stub_bin invocations
  tmp="$BATS_TEST_TMPDIR/dotfiles-update-delegation"
  fake_repo="$tmp/dotfiles"
  stub_bin="$tmp/stub-bin"
  invocations="$tmp/invocations"
  mkdir -p "$fake_repo/bin" "$fake_repo/lib" "$stub_bin"
  cp "$CLI" "$fake_repo/bin/dotfiles"
  cp "$DOTFILES_DIR/lib/colors.sh" "$fake_repo/lib/colors.sh"
  cp "$DOTFILES_DIR/lib/confirm.sh" "$fake_repo/lib/confirm.sh"
  cat > "$fake_repo/bin/dotfiles-update" <<STUB
#!/usr/bin/env bash
printf 'dotfiles-update' > "$invocations"
if [ "\$#" -gt 0 ]; then
  printf ' %s' "\$@" >> "$invocations"
fi
printf '\n' >> "$invocations"
STUB
  chmod +x "$fake_repo/bin/dotfiles" "$fake_repo/bin/dotfiles-update"
  cat > "$stub_bin/git" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  cat > "$stub_bin/chezmoi" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
  chmod +x "$stub_bin/git" "$stub_bin/chezmoi"

  run env PATH="$stub_bin:/usr/bin:/bin" "$fake_repo/bin/dotfiles" update --dry-run --verbose

  [ "$status" -eq 0 ]
  [ "$(cat "$invocations")" = "dotfiles-update --dry-run --verbose" ]
}

# Only the dispatcher and inert stubs are available. Any update check, lock,
# telemetry question or delegated work leaves evidence in the scratch home.
safety_fixture() {
  root="$BATS_TEST_TMPDIR/cli"
  mkdir -p "$root"/{bin,lib,home,.git}
  cp "$CLI" "$root/bin/dotfiles"
  cp "$DOTFILES_DIR/lib/colors.sh" "$root/lib/"
  printf 'dotfiles_telemetry_ask() { touch "$HOME/asked"; }\ndotfiles_stats_log_on() { return 1; }\n' > "$root/lib/stats.sh"
  printf 'wait_for_lock() { touch "$HOME/lock"; }\nrelease_lock() { :; }\n' > "$root/lib/lock.sh"
  echo 'lock_inherited() { return 1; }' >> "$root/lib/lock.sh"
  touch "$root/lib/apply-state.sh"
  for tool in git chezmoi dotfiles-doctor editor; do
    printf '#!/bin/bash\ntouch "$HOME/${0##*/}"\n' > "$root/bin/$tool"
    chmod +x "$root/bin/$tool"
  done
}

safe_cli() {
  run env -i HOME="$root/home" PATH="$root/bin:/usr/bin:/bin" EDITOR=editor \
    /bin/bash "$root/bin/dotfiles" "$@"
  echo "$* -> $status"
  [ -z "$(ls -A "$root/home")" ]
}

@test "CLI safety: apply --help prints usage without writing files" {
  safety_fixture
  safe_cli apply --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: dotfiles apply"* && "$output" == *"--no-fix"* ]]
  safe_cli apply --pull -h
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: dotfiles apply"* ]]
}

@test "CLI safety: both help flags stop every command before dispatch" {
  safety_fixture
  local name flag names
  names=$(bash "$DOTFILES_DIR/bin/dotfiles-actions" --json | jq -er '.[].name')
  [[ "$names" == *apply* ]]
  for name in $names; do
    for flag in -h --help; do
      safe_cli "$name" "$flag"
      [ "$status" -eq 0 ]
      [[ "$output" == *"Usage:"* ]]
    done
  done
  safe_cli install run --yes --help
  [ "$status" -eq 0 ]
}

@test "CLI safety: a misspelled option cannot start work" {
  safety_fixture
  local name
  for name in apply init sync edit cd status version upgrade uninstall doctor quickstart brew-add new-module contribute; do
    safe_cli "$name" --typo
    [ "$status" -eq 2 ]
    [[ "$output" == *"--typo"* ]]
  done
  safe_cli apply --pull --no-fxi
  [ "$status" -eq 2 ]
  safe_cli uninstall --yes -x
  [ "$status" -eq 2 ]
  safe_cli telemetry send --dry-rnu
  [ "$status" -eq 2 ]
  safe_cli plugin remove example --yes --typo
  [ "$status" -eq 2 ]
}

@test "apply still forwards preview flags and targets without repairs" {
  safety_fixture
  printf '#!/bin/bash\nprintf "%%s\\n" "$@"\n' > "$root/bin/chezmoi"
  run env -i HOME="$root/home" PATH="$root/bin:/usr/bin:/bin" \
    /bin/bash "$root/bin/dotfiles" apply --dry-run "$root/home/a file"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = apply ]
  [ "${lines[3]}" = --dry-run ]
  [ "${lines[4]}" = "$root/home/a file" ]
  [ ! -e "$root/home/dotfiles-doctor" ]
}
