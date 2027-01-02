#!/bin/bash
# Background setup snapshot, compare and stale-plist check (#1424).
# Sourced by bin/dotfiles-background-parity.
#
# A snapshot is plain text, one fact per line. It holds no secret, no
# environment value and no host name. Home paths are written as ~.
#
#   # dotfiles background-parity v1
#   setting <key>=<value>          a choice that feeds the jobs below
#   job <label> want=<on|off> state=<loaded|unloaded|disabled|missing|off> name=<launcher|-> plist=<sha256|->
#   retired <label>                a retired job is still installed or loaded
#   unexpected <label>             a com.dotfiles.* job with no template here
#   agentbrew <label> state=<loaded|unloaded|disabled> name=<launcher|-> plist=<sha256|->
#   power <ac|battery> <key>=<value>
#
# want comes from the same should_skip_agent rules that `dotfiles apply` uses,
# so a job that settings or missing tools turn off is "intended", not drift.
# name is the launcher name that macOS shows in Background App Activity.
#
# Overrides for tests: DOTFILES_LAUNCHCTL, DOTFILES_PMSET_BIN,
# DOTFILES_PARITY_SETTINGS (key=value lines that replace the chezmoi read).

BGP_LAUNCHCTL="${DOTFILES_LAUNCHCTL:-launchctl}"

# Settings that feed the snapshot. arch is added by bgp_settings.
BGP_SETTING_KEYS="profile owner_machine auto_sync auto_upgrade morning_schedule morning_hour morning_minute dotfiles_dir launchagents_off capslock_control endpoint_hardening keep_awake_tools local_ai_agents is_enterprise git_maintenance agent_scratch_idle_days local_models_prune_days agent_history_days agent_history_owner_timezone use_ai_tools podman_idle_machine podman_idle_minutes login_apps dashboards"
# The subset that changes a rendered plist. A plist hash that differs while one
# of these differs is intended, not drift.
BGP_PLIST_SETTING_KEYS="arch dotfiles_dir morning_schedule morning_hour morning_minute agent_scratch_idle_days local_models_prune_days agent_history_days agent_history_owner_timezone use_ai_tools endpoint_hardening podman_idle_machine podman_idle_minutes"

bgp_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    sha256sum | cut -d' ' -f1
  fi
}

# bgp_normalise: copy stdin to stdout with the home path written as ~.
bgp_normalise() {
  awk 'BEGIN { h = ENVIRON["HOME"] }
    { if (h == "") { print; next }
      out = ""
      while ((i = index($0, h)) > 0) { out = out substr($0, 1, i - 1) "~"; $0 = substr($0, i + length(h)) }
      print out $0 }'
}

bgp_plist_hash() { bgp_normalise < "$1" | bgp_sha256; }

# bgp_job_name <plist>: the launcher name, or - when the plist has none.
bgp_job_name() {
  local p
  p="$(/usr/bin/plutil -extract Program raw -expect string -o - "$1" 2>/dev/null)" ||
    p="$(/usr/bin/plutil -extract ProgramArguments.0 raw -expect string -o - "$1" 2>/dev/null)" || p=""
  p="${p##*/}"
  printf '%s' "${p:--}"
}

# bgp_settings: key=value lines, sorted. A value keeps letters, digits and
# _ , . / ~ - only. Clear invalid profile gates before removing characters.
# An unreadable chezmoi gives no lines.
bgp_settings() {
  local tmpl="" key out
  if [ -n "${DOTFILES_PARITY_SETTINGS+x}" ]; then
    out="$DOTFILES_PARITY_SETTINGS"
  else
    for key in $BGP_SETTING_KEYS; do
      tmpl="$tmpl$key={{ \$v := dig \"$key\" \"\" . }}{{ if kindIs \"slice\" \$v }}{{ join \",\" \$v }}{{ else }}{{ \$v }}{{ end }}
"
    done
    out="$(chezmoi execute-template "$tmpl" 2>/dev/null)" || out=""
  fi
  [ -n "$out" ] || return 0
  {
    printf '%s\n' "$out"
    printf 'arch=%s\n' "$(uname -m)"
  } | awk '
    /^profile=/ && !/^profile=(core|full)$/ { $0 = "profile=" }
    /^is_enterprise=/ && !/^is_enterprise=(true|false)$/ { $0 = "is_enterprise=" }
    { print }
  ' | tr -cd '[:alnum:]_=,./~\n-' | awk 'NF' | LC_ALL=C sort -u
}

# bgp_setting <key> <default>: one value from BGP_SETTINGS.
bgp_setting() {
  local v
  v="$(printf '%s\n' "${BGP_SETTINGS:-}" | awk -v k="$1" 'index($0, k "=") == 1 { print substr($0, length(k) + 2); exit }')"
  printf '%s' "${v:-$2}"
}

# bgp_load_skip_rules <dotfiles dir>: define should_skip_agent from the apply
# script, with the variables it reads taken from BGP_SETTINGS.
bgp_load_skip_rules() {
  local root="$1" src podman history_default=0
  SOURCE_DIR="$root"
  PROFILE="$(bgp_setting profile core)"
  if [ "$(bgp_setting owner_machine false)" = true ]; then history_default=7; fi
  AGENT_HISTORY_DAYS="$(bgp_setting agent_history_days "$history_default")"
  export AGENT_HISTORY_DAYS
  AUTO_SYNC="$(bgp_setting auto_sync false)"
  AUTO_UPGRADE="$(bgp_setting auto_upgrade false)"
  MORNING_SCHEDULE="$(bgp_setting morning_schedule false)"
  LAUNCHAGENT_PROFILE="$PROFILE"
  LAUNCHAGENT_OPTOUT="$(bgp_setting launchagents_off "")"
  LAUNCHAGENT_PREFERENCES_READABLE=true
  CAPSLOCK_CONTROL="$(bgp_setting capslock_control false)"
  ENDPOINT_HARDENING="$(bgp_setting endpoint_hardening true)"
  IS_ENTERPRISE="$(bgp_setting is_enterprise false)"
  LOCAL_AI_AGENTS="$(bgp_setting local_ai_agents false)"
  if [ "$PROFILE" = full ]; then KEEP_AWAKE_TOOLS="$(bgp_setting keep_awake_tools true)"; else KEEP_AWAKE_TOOLS="$(bgp_setting keep_awake_tools false)"; fi
  podman="$(bgp_setting podman_idle_machine "")"
  if [[ "$podman" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]]; then PODMAN_IDLE_ENABLED=true; else PODMAN_IDLE_ENABLED=false; fi
  DASHBOARDS="$(bgp_setting dashboards false)"
  CHROME_DOCK_GUARD="${DOTFILES_CHROME_DOCK_GUARD:-true}"
  export SOURCE_DIR PROFILE AUTO_SYNC AUTO_UPGRADE MORNING_SCHEDULE LAUNCHAGENT_PROFILE LAUNCHAGENT_OPTOUT \
    LAUNCHAGENT_PREFERENCES_READABLE CAPSLOCK_CONTROL ENDPOINT_HARDENING IS_ENTERPRISE LOCAL_AI_AGENTS \
    KEEP_AWAKE_TOOLS PODMAN_IDLE_ENABLED CHROME_DOCK_GUARD DASHBOARDS
  # shellcheck source=launchagent-preferences.sh
  source "$root/lib/launchagent-preferences.sh"
  # shellcheck source=opencode-version.sh
  [ -f "$root/lib/opencode-version.sh" ] && source "$root/lib/opencode-version.sh"
  src="$root/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
  if [ -f "$src" ]; then
    # shellcheck disable=SC1090
    eval "$(sed -n '/^_core_option() {/,/^}/p; /^should_skip_agent() {/,/^}/p' "$src")"
  fi
  declare -F should_skip_agent >/dev/null || should_skip_agent() { return 1; }
  # Same Dock guard rule as the apply script (core option chrome.dock_guard).
  if [ -z "${DOTFILES_CHROME_DOCK_GUARD:-}" ] && [ -f "$root/lib/chrome-purpose-options.sh" ] && declare -F _core_option >/dev/null; then
    # shellcheck source=chrome-purpose-options.sh
    source "$root/lib/chrome-purpose-options.sh"
    chrome_dock_guard_enabled "$(_core_option chrome.dock_guard)" "$(_core_option chrome.purpose_headed)" ||
      CHROME_DOCK_GUARD=false
  fi
}

# bgp_label_state <label> <plist>: loaded, unloaded or disabled.
bgp_label_state() {
  if "$BGP_LAUNCHCTL" print "gui/$(id -u)/$1" >/dev/null 2>&1; then
    echo loaded
  elif launchagent_disabled "$1"; then
    echo disabled
  else
    echo unloaded
  fi
}

# bgp_power: the power settings that macos.sh manages, from pmset.
bgp_power() {
  local pmset="${DOTFILES_PMSET_BIN:-/usr/bin/pmset}" out
  [ -x "$pmset" ] || return 0
  out="$("$pmset" -g custom 2>/dev/null)" || return 0
  [ -n "$out" ] || return 0
  printf '%s\n' "$out" | awk '
    BEGIN {
      n = split("powermode sleep disksleep womp tcpkeepalive networkoversleep powernap displaysleep lidwake", a, " ")
      for (i = 1; i <= n; i++) want["ac " a[i]] = 1
      n = split("powernap displaysleep sleep disksleep tcpkeepalive networkoversleep lidwake", b, " ")
      for (i = 1; i <= n; i++) want["battery " b[i]] = 1
    }
    /^Battery Power:/ { sec = "battery"; next }
    /^AC Power:/ { sec = "ac"; next }
    sec != "" && NF >= 2 { val[sec " " $1] = $2 }
    END {
      for (k in want) { split(k, p, " "); v = (k in val) ? val[k] : "-"; print "power " p[1] " " p[2] "=" v }
    }'
}

# bgp_snapshot <dotfiles dir>: print the snapshot.
bgp_snapshot() {
  local root="$1" agents="$HOME/Library/LaunchAgents" src label short plist want state hash name loaded_list jobs=""
  BGP_SETTINGS="$(bgp_settings)"
  bgp_load_skip_rules "$root"
  launchagent_read_disabled "$BGP_LAUNCHCTL"
  loaded_list="$("$BGP_LAUNCHCTL" list 2>/dev/null | awk 'NR > 1 { print $3 }' || true)"
  {
    if [ -n "$BGP_SETTINGS" ]; then
      printf '%s\n' "$BGP_SETTINGS" | sed 's/^/setting /'
    else
      echo "setting unreadable=true"
    fi
    for src in "$root"/launchagents/com.dotfiles.*.plist.tmpl "$root"/launchagents/com.dotfiles.*.plist; do
      [ -f "$src" ] || continue
      label="${src##*/}"; label="${label%.tmpl}"; label="${label%.plist}"
      short="${label#com.dotfiles.}"
      jobs="$jobs $label "
      plist="$agents/$label.plist"
      if should_skip_agent "$short"; then want=off; else want=on; fi
      if [ -f "$plist" ]; then
        state="$(bgp_label_state "$label")"; hash="$(bgp_plist_hash "$plist")"; name="$(bgp_job_name "$plist")"
      else
        hash=-; name=-
        if [ "$want" = on ]; then state=missing; else state=off; fi
        case "
$loaded_list
" in *"
$label
"*) state=loaded ;; esac
      fi
      echo "job $label want=$want state=$state name=$name plist=$hash"
    done
    # Retired jobs and extra jobs, from the files on disk and from launchd.
    for plist in "$agents"/*.plist; do
      [ -f "$plist" ] || continue
      label="${plist##*/}"; label="${label%.plist}"
      bgp_extra_line "$label" "$jobs" "$plist"
    done
    while IFS= read -r label; do
      [ -n "$label" ] || continue
      [ -f "$agents/$label.plist" ] && continue
      bgp_extra_line "$label" "$jobs" ""
    done <<< "$loaded_list"
    bgp_power
  } | LC_ALL=C sort -u | { echo "# dotfiles background-parity v1"; cat; }
}

# bgp_extra_line <label> <known jobs> <plist or empty>: a retired, unexpected
# or agentbrew line, or nothing for any other label.
bgp_extra_line() {
  local label="$1" jobs="$2" plist="$3" state hash name
  if launchagent_retired "$label"; then
    echo "retired $label"
    return 0
  fi
  case "$label" in
    com.dotfiles.*)
      case "$jobs" in *" $label "*) return 0 ;; esac
      echo "unexpected $label" ;;
    com.agentbrew.*)
      state="$(bgp_label_state "$label")"
      hash=-; name=-
      if [ -n "$plist" ]; then hash="$(bgp_plist_hash "$plist")"; name="$(bgp_job_name "$plist")"; fi
      echo "agentbrew $label state=$state name=$name plist=$hash" ;;
  esac
}

# bgp_compare <snapshot file> <current file>: one line per difference.
#   drift <what>: <detail>. Fix: <the one command>
#   intended <what>: <detail>
bgp_compare() {
  awk -v uid="$(id -u)" -v plistkeys="$BGP_PLIST_SETTING_KEYS" '
    function field(line, name,   n, f, i) {
      n = split(line, f, " ")
      for (i = 3; i <= n; i++) if (index(f[i], name "=") == 1) return substr(f[i], length(name) + 2)
      return ""
    }
    function out(kind, msg) { print kind " " msg }
    FNR == 1 { fileno++ }
    fileno == 1 && FNR == 1 { if ($0 != "# dotfiles background-parity v1") { print "error: the snapshot is not a v1 background-parity snapshot"; bad = 1; exit 2 } next }
    /^#/ { next }
    {
      side = (fileno == 1) ? "S" : "C"
      kind = $1; label = $2
      if (kind == "setting") { split($2, kv, "="); v = substr($2, length(kv[1]) + 2); set[side, kv[1]] = v; keys[kv[1]] = 1 }
      else if (kind == "job") { jobs[label] = 1; has[side, "job", label] = 1; want[side, label] = field($0, "want"); state[side, label] = field($0, "state"); hash[side, label] = field($0, "plist") }
      else if (kind == "retired") { has[side, "retired", label] = 1; retired[label] = 1 }
      else if (kind == "unexpected") { has[side, "unexpected", label] = 1; unexpected[label] = 1 }
      else if (kind == "agentbrew") { ab[label] = 1; has[side, "agentbrew", label] = 1; state[side, "ab", label] = field($0, "state"); hash[side, "ab", label] = field($0, "plist") }
      else if (kind == "power") { split($3, kv, "="); pk = $2 " " kv[1]; powers[pk] = 1; pv[side, pk] = substr($3, length(kv[1]) + 2); if (side == "S") spower = 1; else cpower = 1 }
    }
    END {
      if (bad) exit 2
      if (set["C", "unreadable"] == "true") out("drift", "setting: chezmoi settings cannot be read here. Fix: chezmoi doctor")
      nk = split(plistkeys, pk_list, " ")
      for (k in keys) {
        if (k == "unreadable" || set["S", k] == set["C", k]) continue
        out("intended", "setting " k ": here=" set["C", k] " snapshot=" set["S", k])
      }
      settingdiff = ""
      for (i = 1; i <= nk; i++) if (set["S", pk_list[i]] != set["C", pk_list[i]]) { settingdiff = pk_list[i]; break }
      for (l in jobs) {
        if (!has["C", "job", l]) { out("drift", "job " l ": in the snapshot, not in this checkout. Fix: dotfiles update"); continue }
        if (!has["S", "job", l]) { out("drift", "job " l ": in this checkout, not in the snapshot. Fix: dotfiles update on the Mac that wrote the snapshot"); continue }
        wc = want["C", l]; sc = state["C", l]
        if (wc == "on" && sc == "missing") out("drift", "job " l ": missing. Fix: dotfiles apply")
        else if (wc == "on" && sc == "unloaded") out("drift", "job " l ": installed but not loaded. Fix: dotfiles apply")
        else if (wc == "on" && sc == "disabled") out("drift", "job " l ": disabled in launchd. Fix: launchctl enable gui/" uid "/" l " (manual step), then dotfiles apply")
        else if (wc == "off" && sc != "off") out("drift", "job " l ": installed, but this Mac settings turn it off. Fix: dotfiles apply")
        else if (wc != want["S", l]) out("intended", "job " l ": this Mac turns it " wc ", the snapshot turned it " want["S", l] " (settings or installed tools)")
        else if (state["S", l] != sc) out("drift", "job " l ": " sc " here, " state["S", l] " in the snapshot. Fix: dotfiles apply on the Mac that wrote the snapshot, then take a new snapshot")
        else if (wc == "on" && hash["S", l] != hash["C", l]) {
          if (settingdiff != "") out("intended", "job " l ": the plist differs because setting " settingdiff " differs")
          else out("drift", "job " l ": the plist differs from the snapshot. Fix: dotfiles apply")
        }
      }
      for (l in retired) if (has["C", "retired", l]) {
        if (l ~ /(agent-keepawake|cascade-caffeinate)$/) out("drift", "retired " l ": installed or loaded. Fix: dotfiles-retire-keepawake")
        else out("drift", "retired " l ": installed or loaded. Fix: dotfiles-launchagent-drift --fix")
      }
      for (l in unexpected) if (has["C", "unexpected", l]) out("drift", "unexpected " l ": no template here. Fix: dotfiles apply")
      for (l in ab) {
        if (!has["C", "agentbrew", l]) out("drift", "agentbrew " l ": in the snapshot, not here. Fix: agentbrew sync")
        else if (!has["S", "agentbrew", l]) out("drift", "agentbrew " l ": here, not in the snapshot. Fix: agentbrew sync on the Mac that wrote the snapshot")
        else if (state["S", "ab", l] != state["C", "ab", l]) out("drift", "agentbrew " l ": " state["C", "ab", l] " here, " state["S", "ab", l] " in the snapshot. Fix: agentbrew sync")
        else if (hash["S", "ab", l] != hash["C", "ab", l]) out("drift", "agentbrew " l ": the plist differs from the snapshot. Fix: agentbrew sync")
      }
      if (spower && cpower) for (k in powers) if (pv["S", k] != pv["C", k]) {
        split(k, p, " ")
        out("drift", "power " p[1] " " p[2] ": here=" ((("C", k) in pv) ? pv["C", k] : "-") " snapshot=" ((("S", k) in pv) ? pv["S", k] : "-") ". Fix: manual step: run dotfiles apply in a terminal that can use sudo (it sets pmset)")
      }
    }
  ' "$1" "$2" | LC_ALL=C sort
}

# bgp_stale_jobs <dotfiles dir>: the label of each installed job whose plist
# differs from what its template renders now. `dotfiles apply` rewrites such a
# plist; one that is still stale after an apply was written by an older
# version and the current apply did not upgrade it.
bgp_stale_jobs() {
  local root="$1" agents="$HOME/Library/LaunchAgents" src label short plist rendered
  command -v chezmoi >/dev/null 2>&1 || return 0
  BGP_SETTINGS="$(bgp_settings)"
  bgp_load_skip_rules "$root"
  launchagent_read_disabled "$BGP_LAUNCHCTL"
  rendered="$(mktemp "${TMPDIR:-/tmp}/dotfiles-parity.XXXXXX")" || return 0
  for src in "$root"/launchagents/com.dotfiles.*.plist.tmpl "$root"/launchagents/com.dotfiles.*.plist; do
    [ -f "$src" ] || continue
    label="${src##*/}"; label="${label%.tmpl}"; label="${label%.plist}"
    short="${label#com.dotfiles.}"
    plist="$agents/$label.plist"
    [ -f "$plist" ] || continue
    # apply changes the Chrome plist after rendering it; compare nothing here.
    [ "$short" != agent-browser-chrome ] || continue
    should_skip_agent "$short" && continue
    launchagent_disabled "$label" && continue
    if [[ "$src" == *.tmpl ]]; then
      chezmoi execute-template --source "$root" < "$src" > "$rendered" 2>/dev/null || continue
    else
      cp "$src" "$rendered"
    fi
    cmp -s "$rendered" "$plist" || printf '%s\n' "$label"
  done
  rm -f "$rendered"
}
