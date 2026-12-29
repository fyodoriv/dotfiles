#!/usr/bin/env bats
# Functional tests for dotfiles-load-sampler — on-disk load history

load test_helper

SAMPLER_CMD="$BATS_TEST_DIRNAME/../bin/dotfiles-load-sampler"

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_BIN="$TEST_DIR/mockbin"
  mkdir -p "$TEST_BIN" "$TEST_DIR/home"
  export HOME="$TEST_DIR/home"
  export DOTFILES_LOAD_SAMPLES="$TEST_DIR/load-samples.tsv"

  cat > "$TEST_BIN/sysctl" <<'MOCK'
#!/bin/bash
case "$*" in
  *vm.loadavg*) echo "{ ${MOCK_LOAD:-1.50} 2.00 3.00 }" ;;
  *hw.ncpu*) echo 10 ;;
  *kern.memorystatus_level*) echo 64 ;;
  *vm.swapusage*) echo "total = 2048.00M  used = 512.25M  free = 1535.75M  (encrypted)" ;;
esac
MOCK
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in
  *"-o pid=,"*) printf '11 1 98.0 /usr/bin/node\n12 1 40.5 /System/WindowServer\n13 1 3.0 /bin/zsh\n14 1 1.0 /bin/ls\n' ;;
  *"-o pid="*) printf '1\n2\n3\n' ;;
esac
MOCK
  chmod +x "$TEST_BIN/sysctl" "$TEST_BIN/ps"
}

teardown() {
  rm -rf "$TEST_DIR"
}

@test "load-sampler script exists and is executable" {
  [ -x "$SAMPLER_CMD" ]
}

@test "load-sampler --help prints usage" {
  run "$SAMPLER_CMD" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage"* ]]
}

@test "load-sampler appends one TSV row with load, memory, swap, and top processes" {
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 1 ]
  row="$(cat "$DOTFILES_LOAD_SAMPLES")"
  [ "$(printf '%s' "$row" | cut -f3)" = "1.50" ]
  [ "$(printf '%s' "$row" | cut -f6)" = "10" ]
  [ "$(printf '%s' "$row" | cut -f7)" = "64" ]
  [ "$(printf '%s' "$row" | cut -f8)" = "512" ]
  [ "$(printf '%s' "$row" | cut -f9)" = "3" ]
  [[ "$(printf '%s' "$row" | cut -f10)" == "node:98.0 WindowServer:40.5 zsh:3.0" ]]
}

@test "load-sampler records CPU busy % so blocked-thread load is not read as CPU saturation" {
  # Sum of %cpu (98 + 40.5 + 3 + 1 = 142.5) over 10 CPUs = 14%.
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(cut -f11 "$DOTFILES_LOAD_SAMPLES")" = "14" ]
}

@test "load-sampler survives a long process list (no SIGPIPE under pipefail)" {
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in *"-o pid=,"*) for i in $(seq 1 20000); do echo "$i 1 1.0 /usr/bin/proc$i"; done ;; esac
MOCK
  chmod +x "$TEST_BIN/ps"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 1 ]
}

@test "load-sampler keeps only the newest rows" {
  for _ in 1 2 3 4; do
    env PATH="$TEST_BIN:$PATH" DOTFILES_LOAD_SAMPLER_MAX_ROWS=2 "$SAMPLER_CMD"
  done
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 2 ]
}

@test "load-sampler --report names the peak, overload rows, and gaps" {
  now=$(date +%s)
  printf '%s\tt1\t4.00\t0\t0\t10\t60\t0\t300\tnode:10\n' "$((now - 4000))" > "$DOTFILES_LOAD_SAMPLES"
  printf '%s\tt2\t25.00\t0\t0\t10\t20\t900\t900\tnode:400.0 bash:50\t87\n' "$((now - 3970))" >> "$DOTFILES_LOAD_SAMPLES"
  printf '%s\tt3\t3.00\t0\t0\t10\t60\t0\t300\tzsh:1\n' "$((now - 60))" >> "$DOTFILES_LOAD_SAMPLES"
  run "$SAMPLER_CMD" --report 24
  [ "$status" -eq 0 ]
  [[ "$output" == *"peak load1 25.00"* ]]
  [[ "$output" == *"overload rows (load1 > 20): 1 (33.3% of rows)"* ]]
  [[ "$output" == *"gap"*"t2"* ]]
  [[ "$output" == *"peak CPU busy 87%"* ]]
}

@test "load-sampler --report names the top processes that recur in overload rows (#1519)" {
  now=$(date +%s)
  printf '%s\tt1\t25.00\t0\t0\t10\t60\t0\t900\tnode:100 mediaanalysisd:60 node:20\n' "$((now - 120))" > "$DOTFILES_LOAD_SAMPLES"
  printf '%s\tt2\t30.00\t0\t0\t10\t60\t0\t900\tmediaanalysisd:40 b:1 c:1\n' "$((now - 90))" >> "$DOTFILES_LOAD_SAMPLES"
  printf '%s\tt3\t3.00\t0\t0\t10\t60\t0\t900\tidle:1\n' "$((now - 60))" >> "$DOTFILES_LOAD_SAMPLES"
  run "$SAMPLER_CMD" --report 24
  [ "$status" -eq 0 ]
  [[ "$output" == *"most frequent top processes in overload rows"*"mediaanalysisd: 2 rows (100.0%), CPU 50%"*"b: 1 rows (50.0%), CPU 1%"*"c: 1 rows"*"node: 1 rows (50.0%), CPU 120%"* ]]
  [[ "$output" != *"idle"*"rows ("* ]]
}

@test "load-sampler --report flags kernel-stall rows: high load at low CPU busy" {
  now=$(date +%s)
  printf '%s\tt1\t120.00\t0\t0\t10\t60\t0\t900\tGeForceNOW:40 WindowServer:20\t14\n' "$((now - 120))" > "$DOTFILES_LOAD_SAMPLES"
  printf '%s\tt2\t120.00\t0\t0\t10\t60\t0\t900\tnode:900\t95\n' "$((now - 90))" >> "$DOTFILES_LOAD_SAMPLES"
  run "$SAMPLER_CMD" --report 24
  [ "$status" -eq 0 ]
  [[ "$output" == *"kernel-stall rows (load1 > 80 at CPU busy < 35%): 1, last at t1 (top: GeForceNOW:40 WindowServer:20)"* ]]
}

@test "load-sampler --report says nothing about stalls when there are none" {
  printf '%s\tt1\t3.00\t0\t0\t10\t60\t0\t300\tzsh:1\t5\n' "$(date +%s)" > "$DOTFILES_LOAD_SAMPLES"
  run "$SAMPLER_CMD" --report 24
  [[ "$output" != *"kernel-stall"* ]]
}

@test "load-sampler LaunchAgent runs the sampler every 30 seconds" {
  local plist="$BATS_TEST_DIRNAME/../launchagents/com.dotfiles.load-sampler.plist.tmpl"
  [ -f "$plist" ]
  grep -q 'bin/dotfiles-load-sampler' "$plist"
  grep -A1 'StartInterval' "$plist" | grep -q '<integer>30</integer>'
}

@test "load-sampler keeps a process name with a space whole (#308)" {
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in
  *"-o pid=,"*) printf '21 1 156.3 /Library/Application Support/Vendor/zdpclassifier\n22 1 43.8 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome\n23 1 3.0 /bin/zsh\n' ;;
  *"-o pid="*) printf '1\n2\n' ;;
esac
MOCK
  chmod +x "$TEST_BIN/ps"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  row="$(cat "$DOTFILES_LOAD_SAMPLES")"
  # A space inside a name becomes "_": the top list itself is space-separated.
  [[ "$(printf '%s' "$row" | cut -f10)" == "zdpclassifier:156.3 Google_Chrome:43.8 zsh:3.0" ]]
}

@test "load-sampler records pid, parent, and only the executable name for each top process (#358)" {
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in
  *"command= -p 501"*) echo "node /repo/node_modules/.bin/vitest run --token=abc123secret" ;;
  *"command= -p 502"*) echo "/System/WindowServer -daemon" ;;
  *"command= -p 503"*) echo "-zsh" ;;
  *"comm= -p 400"*) echo "/Users/x/.local/bin/claude" ;;
  *"comm= -p 1"*) echo "/sbin/launchd" ;;
  *"-o pid=,"*) printf '501 400 98.0 /usr/bin/node\n502 1 40.5 /System/WindowServer\n503 400 3.0 /bin/zsh\n504 1 1.0 /bin/ls\n' ;;
  *"-o pid="*) printf '1\n2\n3\n' ;;
esac
MOCK
  chmod +x "$TEST_BIN/ps"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  owners="$(cut -f12 "$DOTFILES_LOAD_SAMPLES")"
  [ "$owners" = "501/400/claude/node | 502/1/launchd/WindowServer | 503/400/claude/zsh" ]
  [ "$(cut -f10 "$DOTFILES_LOAD_SAMPLES")" = "node:98.0 WindowServer:40.5 zsh:3.0" ]
}

@test "load-sampler drops attached, colon and separate passwords (#1140)" {
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in
  *"command= -p 11"*) echo "mysql -u root -pFAKE_SECRET_123" ;;
  *"command= -p 12"*) printf 'curl -u %s https://example.com\n' "$MOCK_CURL_AUTH" ;;
  *"command= -p 13"*) echo "tool --password FAKE_SECRET_123" ;;
  *"comm= -p 1"*) echo "/sbin/launchd" ;;
  *"-o pid=,"*) printf '11 1 98.0 /bin/mysql\n12 1 40.5 /bin/curl\n13 1 3.0 /bin/tool\n' ;;
  *"-o pid="*) printf '11\n12\n13\n' ;;
esac
MOCK
  env PATH="$TEST_BIN:$PATH" MOCK_CURL_AUTH=user:FAKE_SECRET_123 "$SAMPLER_CMD"
  [[ "$(cat "$DOTFILES_LOAD_SAMPLES")" != *FAKE_SECRET* ]]
  [ "$(cut -f12 "$DOTFILES_LOAD_SAMPLES")" = "11/1/launchd/mysql | 12/1/launchd/curl | 13/1/launchd/tool" ]
}

@test "load-sampler keeps only a known first subcommand for its executable (#1140)" {
  cat > "$TEST_BIN/ps" <<'MOCK'
#!/bin/bash
case "$*" in
  *"command= -p 11"*) echo "/usr/bin/git fetch private-remote" ;;
  *"command= -p 12"*) echo "git private-alias fetch" ;;
  *"command= -p 13"*) echo "curl fetch" ;;
  *"comm= -p 1"*) echo "/sbin/launchd" ;;
  *"-o pid=,"*) printf '11 1 98.0 /usr/bin/git\n12 1 40.5 /usr/bin/git\n13 1 3.0 /bin/curl\n' ;;
  *"-o pid="*) printf '11\n12\n13\n' ;;
esac
MOCK
  env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$(cut -f12 "$DOTFILES_LOAD_SAMPLES")" = "11/1/launchd/git fetch | 12/1/launchd/git | 13/1/launchd/curl" ]
}

@test "load-sampler keeps new, existing and rotated samples private (#1140)" {
  umask 022
  export PATH="$TEST_BIN:$PATH" DOTFILES_LOAD_SAMPLER_MAX_ROWS=2
  "$SAMPLER_CMD"
  [ "$(stat -f %Lp "$DOTFILES_LOAD_SAMPLES")" = 600 ]
  chmod 644 "$DOTFILES_LOAD_SAMPLES"
  "$SAMPLER_CMD"
  [ "$(stat -f %Lp "$DOTFILES_LOAD_SAMPLES")" = 600 ]
  touch "$DOTFILES_LOAD_SAMPLES.tmp"
  chmod 644 "$DOTFILES_LOAD_SAMPLES.tmp"
  "$SAMPLER_CMD"
  [ "$(stat -f %Lp "$DOTFILES_LOAD_SAMPLES")" = 600 ]
}

@test "load-sampler rewrites a full history only when it is 10% over the limit (#1699)" {
  export PATH="$TEST_BIN:$PATH" DOTFILES_LOAD_SAMPLER_MAX_ROWS=100
  seq 100 > "$DOTFILES_LOAD_SAMPLES"
  inode="$(ls -i "$DOTFILES_LOAD_SAMPLES" | awk '{ print $1 }')"
  "$SAMPLER_CMD"
  # Appended in place: a rewrite would move a new file over this one.
  [ "$(ls -i "$DOTFILES_LOAD_SAMPLES" | awk '{ print $1 }')" = "$inode" ]
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 101 ]
  seq 110 > "$DOTFILES_LOAD_SAMPLES"
  "$SAMPLER_CMD"
  # Over the slack: cut back to the newest rows, never below the limit.
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 100 ]
  [ "$(head -1 "$DOTFILES_LOAD_SAMPLES")" = 12 ]
}

@test "load-sampler waits for a copy that is writing, so no row is lost to a trim (#1699)" {
  export PATH="$TEST_BIN:$PATH"
  exec 8>> "$DOTFILES_LOAD_SAMPLES.lock"
  perl -MFcntl=:flock -e 'open(my $f, ">&=", 8) or die; flock($f, LOCK_EX) or die'
  "$SAMPLER_CMD" 8>&- 3>&- &
  pid=$!
  sleep 2
  early="$(cat "$DOTFILES_LOAD_SAMPLES" 2>/dev/null || true)"
  exec 8>&-
  wait "$pid"
  [ -z "$early" ]
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 1 ]
}

@test "load-sampler fails without appending when a trim outlasts the lock timeout (#1723)" {
  export PATH="$TEST_BIN:$PATH" DOTFILES_LOAD_SAMPLER_MAX_ROWS=10
  seq 11 > "$DOTFILES_LOAD_SAMPLES"
  # Stand in for the trimmer between tail and mv. Its snapshot is already fixed.
  exec 8>> "$DOTFILES_LOAD_SAMPLES.lock"
  perl -MFcntl=:flock -e 'open(my $f, ">&=", 8) or die; flock($f, LOCK_EX) or die'
  run --separate-stderr "$SAMPLER_CMD" 8>&-
  exec 8>&-
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "load-sampler: could not lock sample history, skipped this sample" ]
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 11 ]
  "$SAMPLER_CMD"
  [ "$(wc -l < "$DOTFILES_LOAD_SAMPLES")" -eq 10 ]
}

@test "load-sampler counts live heavy-run holders and skips ended and crashed runs (#887)" {
  export HEAVY_RUN_DIR="$TEST_DIR/heavy"
  mkdir -p "$HEAVY_RUN_DIR/slots"
  exec 6>> "$HEAVY_RUN_DIR/lock" 7>> "$HEAVY_RUN_DIR/slots/s1" 8>> "$HEAVY_RUN_DIR/slots/2"
  perl -MFcntl=:flock -e '
    for (6..8) {
      open(my $f, ">&=", $_) or die;
      flock($f, $_ == 6 ? LOCK_SH : LOCK_EX) or die;
    }
  '
  # Normal runs share the queue lock. A stale exclusive record adds nothing.
  printf '10:00:00 pid=%s cwd=/x cmd=a\nproject=/x\n' "$$" > "$HEAVY_RUN_DIR/owner"
  printf '10:00:00 pid=%s cwd=/x cmd=b\n' "$$" > "$HEAVY_RUN_DIR/slots/s1.owner"
  printf '10:00:00 pid=%s cwd=/x cmd=c\n' "$$" > "$HEAVY_RUN_DIR/slots/2.owner"
  : > "$HEAVY_RUN_DIR/slots/s3.owner"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(cut -f13 "$DOTFILES_LOAD_SAMPLES")" = "2" ]

  exec 7>&- 8>&-
  perl -MFcntl=:flock -e 'open(my $f, ">&=", 6) or die; flock($f, LOCK_EX) or die'
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(tail -1 "$DOTFILES_LOAD_SAMPLES" | cut -f13)" = "1" ]
}

@test "load-sampler ignores a reused PID in an unlocked slot after restart (#1712)" {
  export HEAVY_RUN_DIR="$TEST_DIR/heavy"
  mkdir -p "$HEAVY_RUN_DIR/slots"
  : > "$HEAVY_RUN_DIR/slots/s1"
  printf '10:00:00 pid=%s cwd=/x cmd=old\n' "$$" > "$HEAVY_RUN_DIR/slots/s1.owner"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(cut -f13 "$DOTFILES_LOAD_SAMPLES")" = "0" ]
}

@test "load-sampler records 0 holders when heavy-run has no state folder (#887)" {
  export HEAVY_RUN_DIR="$TEST_DIR/none"
  run env PATH="$TEST_BIN:$PATH" "$SAMPLER_CMD"
  [ "$status" -eq 0 ]
  [ "$(cut -f13 "$DOTFILES_LOAD_SAMPLES")" = "0" ]
}
