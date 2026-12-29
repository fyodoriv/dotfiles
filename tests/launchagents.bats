#!/usr/bin/env bats
# Validate every `launchagents/*.plist*` template/plain plist.
#
# The repo ships a fleet of LaunchAgents — auto-sync, auto-doctor,
# morning, sleepwatcher, upgrade, etc. They're rendered via chezmoi
# templating, copied into ~/Library/LaunchAgents/, and loaded by
# launchctl. Per-agent tests cover specific behaviors (sleepwatcher
# routes to network-watchdog, etc.); this file is the generic gate
# that catches five failure classes across all shipped plists:
#
#   1. plutil refuses the rendered XML (typo, missing closing tag).
#   2. The `Label` doesn't match the filename → launchctl bootout
#      can't find the agent under the expected label.
#   3. The named launcher or its command doesn't resolve to an executable.
#      A bare shell also leaves a generic row in Background App Activity.
#   4. `EnvironmentVariables.LANG` is missing → launchd starts the job
#      with no locale, and Homebrew gawk (the bin/awk shim) then fails
#      every regex match that is not anchored at the start of the line.
#   5. A strict XML parser refuses the rendered file (a double hyphen in a
#      comment), although macOS plutil accepts it.
#
# Closes add-launchagent-plist-validation-test.

REPO_ROOT="$BATS_TEST_DIRNAME/.."
LAUNCHAGENTS="$REPO_ROOT/launchagents"

# Render a plist (template or plain) into a fresh temp file and echo
# the path. Caller is responsible for removing the result.
# Render with a fixed config, not the machine's chezmoi.yaml: a hosted
# runner has none, so `.dotfiles_dir` was missing there. dotfiles_dir points
# at this checkout, so ProgramArguments resolve to the files under test.
setup_file() {
  local root rel
  root="$(cd "$REPO_ROOT" && pwd -P)"
  rel="${root#"$(cd "$HOME" && pwd -P)"/}"
  [ "$rel" != "$root" ] || { echo "launchagents.bats: the checkout must be under HOME ($root)" >&2; return 1; }
  export LAUNCHAGENT_TEST_CONFIG="$BATS_FILE_TMPDIR/chezmoi.yaml"
  cat > "$LAUNCHAGENT_TEST_CONFIG" <<YAML
data:
  dotfiles_dir: "$rel"
  agent_scratch_idle_days: 30
  local_models_prune_days: 14
  morning_hour: 8
  morning_minute: 30
YAML
}

_render_plist() {
  local src="$1"
  local out
  out=$(mktemp)
  if [[ "$src" == *.tmpl ]]; then
    chezmoi execute-template --config "$LAUNCHAGENT_TEST_CONFIG" --source "$REPO_ROOT" < "$src" > "$out"
  else
    cp "$src" "$out"
  fi
  echo "$out"
}

# Parse with Python's strict XML parser and name the source plist on failure.
# macOS plutil accepts a double hyphen in an XML comment; plistlib does not.
_strict_parse() {
  python3 - "$1" "$2" <<'PY'
import plistlib
import sys

try:
    with open(sys.argv[1], "rb") as plist:
        plistlib.load(plist)
except Exception as error:
    raise SystemExit(f"strict XML parse failed for {sys.argv[2]}: {error}")
PY
}

# Pull the first <string> following <key>NAME</key> in a plist.
_plist_string_for_key() {
  local plist="$1" key="$2"
  awk -v k="$key" '
    $0 ~ "<key>" k "</key>" { found = 1; next }
    found && /<string>/ {
      sub(/^[[:space:]]*<string>/, "")
      sub(/<\/string>.*$/, "")
      print
      exit
    }
  ' "$plist"
}

_plist_bool_for_key() {
  local plist="$1" key="$2"
  awk -v k="$key" '
    $0 ~ "<key>" k "</key>" { found = 1; next }
    found && /<true\/>/ { print "true"; exit }
    found && /<false\/>/ { print "false"; exit }
  ' "$plist"
}

# Resolve `prog` as one of: absolute path that exists, or
# Mac-app launcher (/Applications/...) that may legitimately be
# missing on a CI machine. Returns 0 if acceptable.
_program_resolves() {
  local prog="$1"
  case "$prog" in
    "") return 1 ;;  # empty arg
    /Applications/*)
      # Chrome / other Mac apps may not be installed on every machine
      # (CI especially). The plist still has to point at a real path
      # shape; we don't fail when the binary itself is absent.
      return 0
      ;;
    "$HOME/bin/claude")
      # Written at apply time by run_after_claude-wrapper.sh, so a clean
      # runner has none yet. The script must write this exact path.
      grep -qF 'WRAPPER="$HOME/bin/claude"' "$REPO_ROOT/.chezmoiscripts/run_after_claude-wrapper.sh"
      ;;
    "$HOME/.opencode/bin/opencode")
      # Installed by OpenCode's own installer, not dotfiles. The LaunchAgent
      # install script skips opencode-serve when this binary is missing.
      grep -qF '[ ! -x "$HOME/.opencode/bin/opencode" ] && return 0' \
        "$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
      ;;
    /opt/homebrew/*|/usr/local/*)
      # A Homebrew program (sleepwatcher: chezmoi picks /opt/homebrew/sbin
      # when present, else /usr/local/sbin). When its formula is installed
      # the rendered path must exist. Only a clean runner, where the core
      # Brewfile has not run, may lack it, and then the Brewfile must list it.
      local name
      name="$(basename "$prog")"
      [ -x "$prog" ] && return 0
      [ ! -d "/opt/homebrew/Cellar/$name" ] && [ ! -d "/usr/local/Cellar/$name" ] &&
        grep -qF "brew \"$name\"" "$REPO_ROOT/Brewfile.core"
      ;;
    /*)
      # Absolute path — it must exist as an executable file.
      [ -x "$prog" ]
      ;;
    *)
      # Bare command — not currently used by any of our plists, but
      # would resolve via the plist's EnvironmentVariables.PATH at
      # launch time. We don't do that lookup here; flag for review.
      return 1
      ;;
  esac
}

_check_morning_time() {
  local config="$BATS_TEST_TMPDIR/chezmoi.yaml" plist="$BATS_TEST_TMPDIR/morning.plist"
  printf 'data:\n  dotfiles_dir: dotfiles\n' > "$config"
  if [ "$#" -eq 2 ]; then
    printf '  morning_hour: %s\n  morning_minute: %s\n' "$1" "$2" >> "$config"
  fi
  HOME="$BATS_TEST_TMPDIR" chezmoi execute-template --config "$config" --source "$REPO_ROOT" \
    < "$LAUNCHAGENTS/com.dotfiles.morning.plist.tmpl" > "$plist"
  [ "$(plutil -extract StartCalendarInterval.Hour raw -o - "$plist")" = "${1:-8}" ]
  [ "$(plutil -extract StartCalendarInterval.Minute raw -o - "$plist")" = "${2:-30}" ]
}

@test "morning schedule preserves zero minutes" {
  _check_morning_time 7 0
}

@test "morning schedule preserves hour zero" {
  _check_morning_time 0 15
}

@test "morning schedule preserves midnight" {
  _check_morning_time 0 0
}

@test "morning schedule defaults to 08:30 when unset" {
  _check_morning_time
}

@test "every launchagent plist parses with plutil -lint and strict XML" {
  shopt -s nullglob
  local plists=("$LAUNCHAGENTS"/*.plist*)
  shopt -u nullglob
  [ "${#plists[@]}" -gt 0 ] || { echo "no launchagent plists found"; return 1; }

  local src rendered
  for src in "${plists[@]}"; do
    rendered=$(_render_plist "$src")
    plutil -lint "$rendered" >/dev/null 2>&1 || {
      echo "plutil -lint failed for $(basename "$src")"
      plutil -lint "$rendered"
      rm -f "$rendered"
      return 1
    }
    _strict_parse "$rendered" "$(basename "$src")" || {
      rm -f "$rendered"
      return 1
    }
    rm -f "$rendered"
  done
}

@test "strict XML parse rejects a double hyphen in a comment and names the plist" {
  local plist="$BATS_TEST_TMPDIR/bad-comment.plist"
  printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' '<!-- the --hostname flag -->' \
    '<plist version="1.0"><dict/></plist>' > "$plist"
  run _strict_parse "$plist" com.example.bad.plist
  [ "$status" -ne 0 ]
  [[ "$output" == *"strict XML parse failed for com.example.bad.plist"* ]]
}

@test "every launchagent plist Label matches its filename" {
  shopt -s nullglob
  local plists=("$LAUNCHAGENTS"/*.plist*)
  shopt -u nullglob

  local src basename expected actual rendered
  for src in "${plists[@]}"; do
    basename=$(basename "$src")
    # com.dotfiles.morning.plist.tmpl → com.dotfiles.morning
    expected="${basename%.plist*}"
    expected="${expected%.tmpl}"

    rendered=$(_render_plist "$src")
    actual=$(_plist_string_for_key "$rendered" "Label")
    rm -f "$rendered"
    [ "$actual" = "$expected" ] || {
      echo "$basename: Label '$actual' does not match filename-derived '$expected'"
      return 1
    }
  done
}

@test "rendered LaunchAgents use named Programs or an explicit legacy exception" {
  local legacy_jobs=(
    capslock-control
    opencode-serve
    rancher-desktop
    sleepwatcher
  )
  # Remove a job from this list when it switches to a named Program.
  local src label short program argv0 command rendered
  for src in "$LAUNCHAGENTS"/*.plist*; do
    label="$(basename "$src")"
    label="${label%.plist*}"
    short="${label#com.dotfiles.}"
    rendered=$(_render_plist "$src")
    program="$(plutil -extract Program raw -o - "$rendered" 2>/dev/null || true)"
    argv0="$(plutil -extract ProgramArguments.0 raw -o - "$rendered")"
    command="$(plutil -extract ProgramArguments.1 raw -o - "$rendered" 2>/dev/null || true)"
    rm -f "$rendered"
    # A named launcher execs its first argument. Check that command too.
    for entry in "$program" "$argv0" "$command"; do
      if [ "$entry" = /usr/bin/env ]; then
        echo "$label: use an absolute command and EnvironmentVariables"
        return 1
      fi
    done
    case "${program:-$argv0}" in
      /bin/bash|/bin/sh)
        echo "$label: replace the bare shell with a named Program"
        return 1 ;;
    esac
    if [[ " ${legacy_jobs[*]} " == *" $short "* ]]; then
      [ -z "$program" ] || {
        echo "$label: remove the legacy exception when setting Program"
        return 1
      }
      [[ "$argv0" == /usr/bin/hidutil && "$OSTYPE" != darwin* ]] && continue
      _program_resolves "$argv0" || {
        echo "$label: legacy ProgramArguments[0] does not resolve to an executable: $argv0"
        return 1
      }
      continue
    fi
    [ "$program" = "$(cd "$LAUNCHAGENTS" && pwd -P)/bin/dotfiles-${short#dotfiles-}" ] || {
      echo "$label: expected named Program, got ${program:-$argv0}"
      return 1
    }
    [ "$program" = "$argv0" ] && [ -x "$program" ] || {
      echo "$label: named Program must be executable and match ProgramArguments[0]"
      return 1
    }
    [[ "$command" == /usr/bin/hidutil && "$OSTYPE" != darwin* ]] && continue
    _program_resolves "$command" || {
      echo "$label: ProgramArguments[1] does not resolve to an executable: $command"
      return 1
    }
  done
}

@test "two Macs upgrade shell-backed LaunchAgents once under the existing labels" {
  local fixture machine src label
  fixture="$BATS_TEST_TMPDIR"
  sed -n '/^install_plist() {/,/^}/p' \
    "$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl" > "$fixture/install.sh"
  [ -s "$fixture/install.sh" ] || return 2
  for machine in primary second; do
    local home="$fixture/$machine" jobs="$fixture/$machine/rendered"
    mkdir -p "$jobs" "$home/Library/LaunchAgents" "$home/loaded"
    for src in "$LAUNCHAGENTS"/*.plist.tmpl; do
      grep -Eq '<string>/bin/(bash|sh)</string>' "$src" || continue
      label="${src##*/}"
      label="${label%.plist.tmpl}"
      [ "$label" != com.dotfiles.adhoc-sign-bottles ] || continue
      HOME="$home" XDG_STATE_HOME="$home/state" chezmoi execute-template \
        --config "$LAUNCHAGENT_TEST_CONFIG" --source "$REPO_ROOT" < "$src" > "$jobs/$label.plist"
    done
    # Seed launchd and the installed directory with the previous shell form.
    python3 - "$jobs" "$home" <<'PY'
import pathlib
import plistlib
import sys
from xml.parsers.expat import ExpatError

jobs, home = map(pathlib.Path, sys.argv[1:])
plists = sorted(jobs.glob("*.plist"))
assert len(plists) >= 15, plists
for path in plists:
    try:
        job = plistlib.loads(path.read_bytes())
    except (ExpatError, plistlib.InvalidFileException) as error:
        raise SystemExit(f"{path.name}: {error}") from error
    label = job["Label"]
    assert path.name == f"{label}.plist"
    assert job.pop("Program") == job["ProgramArguments"].pop(0)
    assert job["ProgramArguments"][0] in ("/bin/bash", "/bin/sh")
    if label == "com.dotfiles.atuin-daemon":
        assert job["RunAtLoad"] is True and job["KeepAlive"] is True
    if label == "com.dotfiles.telemetry":
        assert job["RunAtLoad"] is True and job["StartInterval"] == 900
        assert not job.get("KeepAlive")
    if label == "com.dotfiles.agent-browser-chrome":
        assert job["RunAtLoad"] is True and job["KeepAlive"] is False
    old = plistlib.dumps(job)
    (home / "Library/LaunchAgents" / path.name).write_bytes(old)
    (home / "loaded" / path.name).write_bytes(old)
PY
    run env HOME="$home" XDG_STATE_HOME="$home/state" SOURCE_DIR="$home" \
      bash -euo pipefail -c '
        source "$1"
        source "$2"
        shift 2
        should_skip_agent() { return 1; }
        launchagent_disabled() { return 1; }
        self_reload_should_defer() { return 1; }
        launchctl() {
          local label="${2##*/}"
          case "$1" in
            print) [ -f "$HOME/loaded/$label.plist" ] ;;
            bootout) rm "$HOME/loaded/$label.plist" && echo "bootout $label" >> "$HOME/calls" ;;
            bootstrap)
              label="${3##*/}"
              [ ! -e "$HOME/loaded/$label" ] && cp "$3" "$HOME/loaded/$label" &&
                echo "bootstrap ${label%.plist}" >> "$HOME/calls" ;;
            *) return 1 ;;
          esac
        }
        failed=0
        failed_names=()
        for pass in 1 2; do
          for src; do
            name="${src##*/}"
            label="${name%.plist}"
            install_plist "$src" "$name" "$label" "${label#com.dotfiles.}"
          done
        done
        [ "$failed" -eq 0 ]
      ' _ "$fixture/install.sh" "$REPO_ROOT/lib/launchagent-preferences.sh" "$jobs"/*.plist
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }

    for src in "$jobs"/*.plist; do
      label="${src##*/}"
      cmp "$src" "$home/Library/LaunchAgents/$label"
      cmp "$src" "$home/loaded/$label"
      printf 'bootout %s\nbootstrap %s\n' "${label%.plist}" "${label%.plist}"
    done > "$home/expected-calls"
    diff -u "$home/expected-calls" "$home/calls"
    diff -r "$jobs" "$home/Library/LaunchAgents"
    diff -r "$jobs" "$home/loaded"
  done
}

@test "each named launcher execs a synthetic payload with unchanged arguments" {
  python3 - "$LAUNCHAGENTS/bin" "$BATS_TEST_TMPDIR" <<'PY'
import pathlib
import subprocess
import sys

launcher_dir, scratch = map(pathlib.Path, sys.argv[1:])
payload = scratch / "payload with spaces"
# Python, not sh: one launcher starts its program with python3.
payload.write_text("""#!/usr/bin/env python3
import os, sys
print(os.getpid(), *sys.argv[1:], sep="\\n")
sys.exit(42)
""")
payload.chmod(0o700)
args = ["two words", "", "*", "-n"]
launchers = sorted(launcher_dir.glob("dotfiles-*"))
assert launchers, launcher_dir
for launcher in launchers:
    proc = subprocess.Popen([launcher, payload, *args], stdout=subprocess.PIPE, text=True)
    out, _ = proc.communicate(timeout=10)
    assert proc.returncode == 42, (launcher, proc.returncode)
    assert out.splitlines() == [str(proc.pid), *args], (launcher, out)
PY
}

@test "every launchagent PATH prepends dotfiles bin before /usr/bin" {
  shopt -s nullglob
  local plists=("$LAUNCHAGENTS"/*.plist*)
  shopt -u nullglob

  local src rendered path first_component
  for src in "${plists[@]}"; do
    rendered=$(_render_plist "$src")
    path=$(_plist_string_for_key "$rendered" "PATH")
    rm -f "$rendered"
    [ -n "$path" ] || continue

    first_component="${path%%:*}"
    [[ "$first_component" == */bin && "$first_component" != "/usr/bin" ]] || {
      echo "$(basename "$src"): first PATH entry must be dotfiles bin shim directory"
      echo "  first=$first_component"
      echo "  PATH=$path"
      return 1
    }
  done
}

@test "every launchagent plist sets LANG=C.UTF-8" {
  shopt -s nullglob
  local plists=("$LAUNCHAGENTS"/*.plist*)
  shopt -u nullglob

  local src rendered lang
  for src in "${plists[@]}"; do
    rendered=$(_render_plist "$src")
    lang=$(plutil -extract EnvironmentVariables.LANG raw -o - "$rendered" 2>/dev/null || true)
    rm -f "$rendered"
    [ "$lang" = "C.UTF-8" ] || {
      echo "$(basename "$src"): EnvironmentVariables.LANG must be C.UTF-8 (got '$lang')"
      return 1
    }
  done
}

@test "launchagent-path template puts ~/.local/bin before /usr/local/bin" {
  local rendered path local_idx usr_local_idx
  rendered=$(_render_plist "$LAUNCHAGENTS/com.dotfiles.dotfiles-sync.plist.tmpl")
  path=$(_plist_string_for_key "$rendered" "PATH")
  rm -f "$rendered"
  [ -n "$path" ]
  local_idx=$(awk -v p="$path" 'BEGIN{n=split(p,a,":"); for(i=1;i<=n;i++) if(a[i] ~ /\.local\/bin$/) {print i; exit}}')
  usr_local_idx=$(awk -v p="$path" 'BEGIN{n=split(p,a,":"); for(i=1;i<=n;i++) if(a[i]=="/usr/local/bin") {print i; exit}}')
  [ -n "$local_idx" ] && [ -n "$usr_local_idx" ] && [ "$local_idx" -lt "$usr_local_idx" ]
}

@test "managed Chrome launchagents do not KeepAlive-reopen during shutdown" {
  local src rendered keepalive
  for src in \
    "$LAUNCHAGENTS/com.dotfiles.agent-browser-chrome.plist.tmpl"; do
    rendered=$(_render_plist "$src")
    keepalive=$(_plist_bool_for_key "$rendered" "KeepAlive")
    rm -f "$rendered"
    [ "$keepalive" = "false" ] || {
      echo "$(basename "$src"): KeepAlive must be false so Chrome stays closed for logout/shutdown"
      return 1
    }
  done
}

@test "no LaunchAgent schedules the retired memory sync fallback" {
  [ ! -e "$LAUNCHAGENTS/com.dotfiles.memory-sync-projects.plist.tmpl" ]
  ! grep -q 'DOTFILES_MEMORY_SYNC_LAUNCHAGENT' "$LAUNCHAGENTS"/*.plist.tmpl
}

@test "weekly history runs after the nightly snapshot at low priority on either owner Mac" {
  local config="$BATS_TEST_TMPDIR/history.yaml" plist="$BATS_TEST_TMPDIR/history.plist"
  for enterprise in true false; do
    for age in default 21; do
      printf 'data:\n  dotfiles_dir: dotfiles\n  owner_machine: true\n  is_enterprise: %s\n' "$enterprise" > "$config"
      [ "$age" = default ] || printf '  agent_history_days: %s\n  agent_history_owner_timezone: Asia/Tokyo\n' "$age" >> "$config"
      chezmoi execute-template --config "$config" --source "$REPO_ROOT" \
        < "$LAUNCHAGENTS/com.dotfiles.agent-history.plist.tmpl" > "$plist"
      python3 - "$plist" "$age" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as source:
    job = plistlib.load(source)
assert job["StartCalendarInterval"] == {"Hour": 4, "Minute": 30}
assert not job.get("RunAtLoad") and "StartInterval" not in job
assert job["Nice"] == 15 and job["LowPriorityIO"] and job["ProcessType"] == "Background"
args = job["ProgramArguments"]
assert args[0] == job["Program"] and args[1].endswith("/bin/agent-history")
assert args[2:] == ["--days", "7" if sys.argv[2] == "default" else sys.argv[2], "--apply"]
assert job["EnvironmentVariables"]["AGENT_HISTORY_WEEKLY"] == "1"
assert job["EnvironmentVariables"]["AGENT_HISTORY_OWNER_TZ"] == ("" if sys.argv[2] == "default" else "Asia/Tokyo")
assert job["StandardErrorPath"] == "/dev/null"
PY
    done
  done
  ! grep -q 'AGENT_HISTORY_DAYS' "$LAUNCHAGENTS/com.dotfiles.agent-scratch-prune.plist.tmpl"
}
