#!/bin/bash
# Core options for the purpose Chrome LaunchAgent (issue #145, step 7).
# These replace overlay post-patches of the rendered plist:
#   chrome.purpose_headed   true  → drop --headless=new (a visible window)
#   chrome.restore_session  true  → add --restore-last-session
#   chrome.quiet_launch     true  → run Chrome through bin/agent-browser-chrome-quiet (#913)
#   chrome.no_freeze        true  → add the flags that keep background tabs running (#913)
#   chrome.restart_on_crash true  → KeepAlive {SuccessfulExit: false} (#913)
#   chrome.dock_guard       false → no com.dotfiles.chrome-dock-guard (#237)
# Values come from config/plugin-options.yaml (default false) and plugins.

# Chrome slows timers and renderers of hidden tabs; agents need them to run.
CHROME_NO_FREEZE_FLAGS=(
  --disable-background-timer-throttling
  --disable-renderer-backgrounding
  --disable-backgrounding-occluded-windows
)

# _chrome_args_index <plist> <arg>: prints the ProgramArguments index of
# <arg>, or fails.
_chrome_args_index() {
  local i=0 v
  while v="$(plutil -extract "ProgramArguments.$i" raw -o - "$1" 2>/dev/null)"; do
    [ "$v" = "$2" ] && { printf '%s' "$i"; return 0; }
    i=$((i + 1))
  done
  return 1
}

# _chrome_args_find <plist> <glob>: prints the index and value (tab
# separated) of the first ProgramArguments entry that matches <glob>.
_chrome_args_find() {
  local i=0 v
  while v="$(plutil -extract "ProgramArguments.$i" raw -o - "$1" 2>/dev/null)"; do
    # shellcheck disable=SC2053 # $2 is a glob on purpose
    [[ "$v" == $2 ]] && { printf '%s\t%s' "$i" "$v"; return 0; }
    i=$((i + 1))
  done
  return 1
}

# _chrome_args_append <plist> <arg>: adds <arg> at the end unless present.
_chrome_args_append() {
  local count
  _chrome_args_index "$1" "$2" >/dev/null && return 0
  count="$(plutil -extract ProgramArguments raw -o - "$1")"
  plutil -insert "ProgramArguments.$count" -string "$2" "$1"
}

# _chrome_quiet_launch <plist>: puts /bin/bash and the quiet launcher right
# before the Chrome binary. The launcher sits next to dotfiles-quit-relay.
_chrome_quiet_launch() {
  local plist="$1" found idx relay launcher
  _chrome_args_find "$plist" '*/agent-browser-chrome-quiet' >/dev/null && return 0
  found="$(_chrome_args_find "$plist" '*/dotfiles-quit-relay')" || return 0
  relay="${found#*$'\t'}"
  launcher="${relay%/*}/agent-browser-chrome-quiet"
  found="$(_chrome_args_find "$plist" '*/Contents/MacOS/*')" || return 0
  idx="${found%%$'\t'*}"
  plutil -insert "ProgramArguments.$idx" -string "$launcher" "$plist"
  plutil -insert "ProgramArguments.$idx" -string /bin/bash "$plist"
}

# chrome_purpose_apply_options <plist> <headed> <restore> [<quiet> <no_freeze> <restart_on_crash>]
# Each value is true or false; a missing one is false.
chrome_purpose_apply_options() {
  local plist="$1" headed="$2" restore="$3" quiet="${4:-false}" no_freeze="${5:-false}"
  local restart="${6:-false}" idx flag
  if [ "$headed" = true ] && idx="$(_chrome_args_index "$plist" --headless=new)"; then
    plutil -remove "ProgramArguments.$idx" "$plist"
  fi
  if [ "$restore" = true ]; then
    _chrome_args_append "$plist" --restore-last-session
  fi
  if [ "$quiet" = true ]; then
    _chrome_quiet_launch "$plist"
  fi
  if [ "$no_freeze" = true ]; then
    for flag in "${CHROME_NO_FREEZE_FLAGS[@]}"; do
      _chrome_args_append "$plist" "$flag"
    done
  fi
  # launchd restarts the job when it exits non-zero (a crash), but not after
  # a quit: Chrome and dotfiles-quit-relay then exit 0.
  if [ "$restart" = true ]; then
    plutil -replace KeepAlive -json '{"SuccessfulExit":false}' "$plist"
  fi
}

# chrome_purpose_running_unchanged <new plist> <installed plist> <domain> <label>
# Succeeds when the new render equals the installed plist and launchd runs
# that job as written, so apply need not restart Chrome and close its tabs
# (#913). Needs lib/launchagent-args.sh; without it, fails (reload).
chrome_purpose_running_unchanged() {
  declare -F launchagent_running_unchanged >/dev/null || return 1
  [ -f "$2" ] && cmp -s "$1" "$2" || return 1
  launchagent_running_unchanged "$3" "$4" "$2"
}

# chrome_dock_guard_enabled <dock_guard:true|false> <headed:true|false>
# Succeeds when the Dock guard should run. A headless purpose Chrome has no
# window, so a Dock click can get stuck in it: the guard stays on there.
chrome_dock_guard_enabled() {
  [ "$1" = false ] && [ "$2" = true ] && return 1
  return 0
}
