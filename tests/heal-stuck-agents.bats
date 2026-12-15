#!/usr/bin/env bats
# Tests for dotfiles-heal-stuck-agents and lib/heal-stuck-agents.sh

HEAL_BIN="$BATS_TEST_DIRNAME/../bin/dotfiles-heal-stuck-agents"
HEAL_LIB="$BATS_TEST_DIRNAME/../lib/heal-stuck-agents.sh"

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  mkdir -p "$TEST_HOME/.local/share/dotfiles/logs" "$TEST_HOME/.ssh/sockets" \
    "$TEST_HOME/.local/share/dotfiles/state"
  export HOME="$TEST_HOME"
  export HEAL_SKIP_NETWORK=1
  export HEAL_SKIP_PS=1
  export HEAL_GIT_UPLOAD_PACK_MAX_AGE_SEC=60
  # shellcheck source=../lib/heal-stuck-agents.sh
  source "$HEAL_LIB"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "heal-stuck-agents exists and is executable" {
  [ -x "$HEAL_BIN" ]
}

@test "heal-stuck-agents supports --dry-run and --fix" {
  grep -q '\-\-dry-run' "$HEAL_BIN"
  grep -q '\-\-fix' "$HEAL_BIN"
  grep -q '\-\-quiet' "$HEAL_BIN"
}

@test "lib: mux master is excluded from hung git session detection" {
  run dotfiles_heal_is_hung_git_session "ssh: git@ghe.example.com [mux]" 9999
  [ "$status" -eq 1 ]
}

@test "lib: young git-upload-pack is not hung" {
  run dotfiles_heal_is_hung_git_session "git-upload-pack git@ghe.example.com" 30
  [ "$status" -eq 1 ]
}

@test "lib: old git-upload-pack is hung" {
  run dotfiles_heal_is_hung_git_session "git-upload-pack git@ghe.example.com" 120
  [ "$status" -eq 0 ]
}

@test "lib: old ssh to configured GHE host is hung" {
  export DOTFILES_GHE_SSH_HOST=ghe.example.com
  run dotfiles_heal_is_hung_git_session "ssh git@ghe.example.com git-upload-pack" 120
  [ "$status" -eq 0 ]
}

@test "lib: etime parser converts hh:mm:ss to seconds" {
  run dotfiles_heal_etime_to_seconds "03:57:51"
  [ "$status" -eq 0 ]
  [ "$output" -eq $((3 * 3600 + 57 * 60 + 51)) ]
}

@test "lib: etime parser converts dd-hh:mm:ss to seconds" {
  run dotfiles_heal_etime_to_seconds "1-02:30:00"
  [ "$status" -eq 0 ]
  [ "$output" -eq $((86400 + 2 * 3600 + 30 * 60)) ]
}

@test "lib: etime parser converts mm:ss to seconds" {
  run dotfiles_heal_etime_to_seconds "05:23"
  [ "$status" -eq 0 ]
  [ "$output" -eq $((5 * 60 + 23)) ]
}

@test "lib: non-numeric age is not a hung git session" {
  run dotfiles_heal_is_hung_git_session "git-upload-pack git@ghe.example.com" "/sbin/launchd"
  [ "$status" -eq 1 ]
}

@test "lib: ps line parser uses etime not command path as age" {
  dotfiles_heal_parse_ps_line "  123 03:57:51 0:01.23 /sbin/launchd"
  [ "$REPLY_PID" = "123" ]
  [ "$REPLY_AGE" -eq $((3 * 3600 + 57 * 60 + 51)) ]
  [ "$REPLY_CPU" = "0:01.23" ]
  [ "$REPLY_ARGS" = "/sbin/launchd" ]
}

@test "heal-stuck-agents --dry-run exits 0 when healthy" {
  run "$HEAL_BIN" --dry-run
  [ "$status" -eq 0 ]
  [[ "$output" == *hung_git=0* ]]
}

@test "heal-stuck-agents writes to log file" {
  "$HEAL_BIN" --quiet --dry-run
  [ -f "$TEST_HOME/.local/share/dotfiles/logs/heal-stuck-agents.log" ]
  grep -q 'heal-stuck-agents' "$TEST_HOME/.local/share/dotfiles/logs/heal-stuck-agents.log"
}

@test "ssh config template has ConnectTimeout and optional GHE keepalive" {
  TMPL="$BATS_TEST_DIRNAME/../private_dot_ssh/private_config.tmpl"
  grep -q 'ConnectTimeout 15' "$TMPL"
  grep -q 'ghe_ssh_host' "$TMPL"
  grep -q 'ControlPersist 300' "$TMPL"
}

@test "heal-stuck-agents has no LaunchAgent of its own" {
  [ ! -e "$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.heal-stuck-agents.plist.tmpl" ]
}

@test "dotfiles-doctor runs heal before module checks on --fix" {
  DOCTOR="$BATS_TEST_DIRNAME/../bin/dotfiles-doctor"
  grep -q 'dotfiles-heal-stuck-agents' "$DOCTOR"
  grep -q 'Proactive heal for stuck agent git sessions' "$DOCTOR"
}

@test "wake recovery selects only old idle Git workers across two ps snapshots" {
  export DOTFILES_GHE_SSH_HOST=github.example.com
  export HEAL_GIT_UPLOAD_PACK_MAX_AGE_SEC=1800
  ps() {
    local cpu=00:00:01 worker=git-upload-pack
    if [ -f "$TEST_DIR/sampled" ]; then
      cpu=00:00:02
      worker=tail
    fi
    touch "$TEST_DIR/sampled"
    # Model the requested columns on both the original and fixed scanner.
    awk -v fields="$*" 'fields ~ /-o time=/ { print; next }
      { sub(/^[^ ]+ [^ ]+ [^ ]+ /, $1 " " $2 " "); print }' <<ROWS
123 45:00 0:00.00 claude -p fix the git-upload-pack hang
124 01:00:00 0:00.00 tail -f /tmp/git-upload-pack.log
125 02:00:00 0:00.00 /usr/bin/ssh -N -L 8443:localhost:443 tunnel@github.example.com
126 40:00 0:00.00 vim notes-ssh-github.example.com.md
127 40:00 0:00.00 ssh git@github.example.com.evil git-upload-pack repo
128 40:00 0:00.00 ssh git@github.example.com uptime
129 40:00 0:00.00 ssh other git@github.example.com git-upload-pack
130 40:00 0:00.00 ssh git@github.example.com [mux]
131 29:59 0:00.00 git-upload-pack repo
132 45:00 $cpu git-upload-pack active
133 45:00 0:00.00 $worker repo
134 45:00 0:00.00 ssh user@github.example.com git-upload-pack repo
135 45:00 0:00.00 ssh -N git@github.example.com git-upload-pack repo
136 45:00 $cpu ssh git@github.example.com git-upload-pack active
137 45:00 - git-upload-pack unknown
138 45:00 0:00.00 ssh -o LocalForward=8080:localhost:80 git@github.example.com git-upload-pack repo
201 30:00 0:00.00 /usr/bin/git-upload-pack repo
202 40:00 00:00:05 ssh git@github.example.com git-upload-pack 'org/repo.git'
203 1-03:00:00 0:01.23 /usr/bin/ssh -o SendEnv=GIT_PROTOCOL -p 22 git@github.example.com git-upload-pack 'org/repo.git'
ROWS
  }
  run dotfiles_heal_list_hung_git_session_pids
  [ "$status" -eq 0 ]
  [ "$output" = $'201\n202\n203' ]
}
