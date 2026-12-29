#!/bin/bash
# shellcheck shell=bash
# Install choices (#1208): the checklist, the plan summary, and the "why"
# screens that show before a permission prompt. One source:
# data/install-choices.json. Bash 3.2 safe (macOS system bash).
#
#   choices_group_off <token>   0 when the user unchecked that preference group
#   choices_explain <id>        print the "why" for a permission, once
#   choices_summary             plan: every item with its "you lose" line
#   choices_permissions         plan: the "why" of each permission prompt
#   choices_checklist ...       interactive checklist; sets CHOICES_* outputs
#   choices_save <config-bin>   save the outputs as settings keys

INSTALL_CHOICES_FILE="${DOTFILES_INSTALL_CHOICES:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/data/install-choices.json}"

# choices_group_off <token>: the apply scripts call this. The env list wins
# (the chezmoi run script exports it); otherwise read the saved setting.
choices_group_off() {
  local list=""
  if [ -n "${DOTFILES_MACOS_GROUPS_OFF+x}" ]; then
    list="$DOTFILES_MACOS_GROUPS_OFF"
  elif command -v chezmoi >/dev/null 2>&1; then
    list="$(chezmoi execute-template '{{ $v := dig "macos_groups_off" (list) . }}{{ if kindIs "slice" $v }}{{ join "," $v }}{{ end }}' 2>/dev/null || true)"
  fi
  case ",$list," in *",$1,"*) return 0 ;; esac
  return 1
}

# choices_explain <permission-id>: print the "why" before the prompt. A
# privacy prompt (TCC) shows its why once per Mac; the password prompt
# (sudo) shows it on every run, because macOS asks every run. Goes to stderr
# so a caller that captures stdout (JSON) never reads it.
choices_explain() {
  local id="$1" why seen
  command -v jq >/dev/null 2>&1 || return 0
  why="$(jq -r --arg id "$id" '.items[] | select(.id == $id and .kind == "permission") | .why' "$INSTALL_CHOICES_FILE" 2>/dev/null)"
  [ -n "$why" ] || return 0
  case " ${CHOICES_EXPLAINED:-} " in *" $id "*) return 0 ;; esac
  CHOICES_EXPLAINED="${CHOICES_EXPLAINED:-} $id"
  seen="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/permission-explained/$id"
  [ "$id" = sudo-power ] || [ ! -e "$seen" ] || return 0
  printf '\n  ℹ Why macOS asks next: %s\n\n' "$why" >&2
  if [ "$id" != sudo-power ]; then
    { mkdir -p "$(dirname "$seen")" && : > "$seen"; } 2>/dev/null || true
  fi
}

# One line per item: id, kind, label, you_lose, save target.
# The save target is list:<setting>:<token> or bool:<setting>.
_choices_rows() {
  jq -r '.items[] | [.id, .kind, .label, .you_lose,
    (.save | if .list then "list:\(.list):\(.token)" else "bool:\(.bool)" end)] | @tsv' "$INSTALL_CHOICES_FILE"
}

# choices_summary: for `dotfiles-install plan`.
choices_summary() {
  local id kind label lose save
  while IFS=$'\t' read -r id kind label lose save; do
    printf '  - [%s] %s\n      %s\n' "$kind" "$label" "$lose"
  done < <(_choices_rows)
}

# choices_permissions: for `plan`, the "why" of each permission, before macOS asks.
choices_permissions() {
  jq -r '.items[] | select(.kind == "permission") | "  - " + .why' "$INSTALL_CHOICES_FILE"
}

# State of one item from the saved config: 1 on, 0 off. A fresh Mac (no
# readable config) starts everything off. A saved list means "tokens that are
# off", so a token missing from it is on; a missing list means nothing was
# unchecked yet, except the preference groups, which follow macos_preferences.
_choices_saved_state() {
  local save="$1" kind list key token val cfg="${CHEZMOI_CONFIG:-$HOME/.config/chezmoi/chezmoi.yaml}"
  [ -f "$cfg" ] && command -v yq >/dev/null 2>&1 && yq -e '.data' "$cfg" >/dev/null 2>&1 || { echo 0; return; }
  kind="${save%%:*}"
  if [ "$kind" = bool ]; then
    key="${save#bool:}"
    val="$(yq -r ".data.\"$key\" // \"\"" "$cfg" 2>/dev/null)"
    [ "$val" = true ] && echo 1 || echo 0
    return
  fi
  list="${save#list:}"; list="${list%%:*}"; token="${save##*:}"
  if [ "$list" = macos_groups_off ]; then
    val="$(yq -r '.data.macos_preferences // ""' "$cfg" 2>/dev/null)"
    [ "$val" = true ] || { echo 0; return; }
  fi
  if yq -e ".data.\"$list\" | select(. != null)" "$cfg" >/dev/null 2>&1; then
    yq -e ".data.\"$list\"[] | select(. == \"$token\")" "$cfg" >/dev/null 2>&1 && echo 0 || echo 1
  else
    echo 1
  fi
}

# choices_checklist <with-preferences:true|false|""> <with-launchagents:0|1>
# Reads answers from stdin (one line of numbers per round; a blank line or
# end of input finishes). Sets CHOICES_MACOS_PREFERENCES, CHOICES_GROUPS_OFF,
# CHOICES_LAUNCHAGENTS_OFF, and CHOICES_BOOLS ("key=value" lines).
choices_checklist() {
  local want_prefs="${1:-}" want_agents="${2:-0}"
  local -a ids=() kinds=() labels=() loses=() saves=() on=()
  local id kind label lose save i j n line tok any rows
  # A process substitution hides jq failures, including partial output.
  if ! rows="$(_choices_rows)" || [ -z "$rows" ]; then
    echo "Cannot load the install checklist. Check jq and $INSTALL_CHOICES_FILE." >&2
    return 1
  fi
  while IFS=$'\t' read -r id kind label lose save; do
    ids+=("$id"); kinds+=("$kind"); labels+=("$label"); loses+=("$lose"); saves+=("$save")
    case "$save" in
      list:macos_groups_off:*)
        if [ "$want_prefs" = true ]; then on+=(1)
        elif [ "$want_prefs" = false ]; then on+=(0)
        else on+=("$(_choices_saved_state "$save")"); fi ;;
      list:launchagents_off:*)
        if [ "$want_agents" = 1 ]; then on+=(1); else on+=("$(_choices_saved_state "$save")"); fi ;;
      *) on+=("$(_choices_saved_state "$save")") ;;
    esac
  done <<< "$rows"
  n="${#ids[@]}"

  printf '\nChoose what dotfiles may change. Nothing is on until you check it.\n'
  printf 'Each unchecked item shows what you lose (after the arrow). Type numbers to switch items (for example: 1 3 5).\n'
  printf 'Type a to check all, n to uncheck all, or press Enter to continue.\n'
  while :; do
    printf '\n'
    for ((i = 0; i < n; i++)); do
      if [ "${on[$i]}" = 1 ]; then printf '  %2d. [x] %s\n' "$((i + 1))" "${labels[$i]}"
      else printf '  %2d. [ ] %s\n        → %s\n' "$((i + 1))" "${labels[$i]}" "${loses[$i]}"; fi
    done
    printf '\nSwitch (numbers, a, n, Enter to continue): '
    line=""
    IFS= read -r line || line=""
    # Piped answers are not echoed, so end the prompt line ourselves.
    [ -t 0 ] || printf '\n'
    [ -n "$line" ] || break
    case "$line" in
      a|A) for ((i = 0; i < n; i++)); do on[$i]=1; done ;;
      n|N) for ((i = 0; i < n; i++)); do on[$i]=0; done ;;
      *)
        for tok in ${line//,/ }; do
          [[ "$tok" =~ ^[0-9]+$ ]] && [ "$tok" -ge 1 ] && [ "$tok" -le "$n" ] || { printf '  ! Skipped "%s": not an item number.\n' "$tok"; continue; }
          i=$((tok - 1))
          if [ "${on[$i]}" = 1 ]; then on[$i]=0; else on[$i]=1; fi
          # Items with the same save target move together.
          for ((j = 0; j < n; j++)); do
            [ "${saves[$j]}" = "${saves[$i]}" ] && on[$j]="${on[$i]}"
          done
          [ "${on[$i]}" = 1 ] || printf '  - Unchecked "%s". %s\n' "${labels[$i]}" "${loses[$i]}"
        done ;;
    esac
  done

  CHOICES_GROUPS_OFF="" CHOICES_LAUNCHAGENTS_OFF="" CHOICES_BOOLS="" any=false
  for ((i = 0; i < n; i++)); do
    case "${saves[$i]}" in
      list:macos_groups_off:*)
        [ "${kinds[$i]}" = preference ] || continue
        if [ "${on[$i]}" = 1 ]; then any=true; else CHOICES_GROUPS_OFF="${CHOICES_GROUPS_OFF:+$CHOICES_GROUPS_OFF,}${saves[$i]##*:}"; fi ;;
      list:launchagents_off:*)
        [ "${on[$i]}" = 1 ] || CHOICES_LAUNCHAGENTS_OFF="${CHOICES_LAUNCHAGENTS_OFF:+$CHOICES_LAUNCHAGENTS_OFF,}${saves[$i]##*:}" ;;
      bool:*)
        # Two items can share one key (they move together); keep the first.
        case "$CHOICES_BOOLS" in *"${saves[$i]#bool:}="*) continue ;; esac
        if [ "${on[$i]}" = 1 ]; then CHOICES_BOOLS="${CHOICES_BOOLS}${saves[$i]#bool:}=true"$'\n'
        else CHOICES_BOOLS="${CHOICES_BOOLS}${saves[$i]#bool:}=false"$'\n'; fi ;;
    esac
  done
  # shellcheck disable=SC2034 # read by bin/dotfiles-install
  CHOICES_MACOS_PREFERENCES="$any"
}

# choices_new_user_launchagents_off: every optional list-based agent token,
# comma-separated. A fresh Mac starts with these off.
choices_new_user_launchagents_off() {
  jq -r '[.items[] | select(.save.list == "launchagents_off") | .save.token] | join(",")' "$INSTALL_CHOICES_FILE"
}

# choices_save <config-bin>: save the checklist outputs as settings keys.
# The caller runs this after chezmoi init, so init cannot overwrite them.
choices_save() {
  local cfg="$1" line key val
  [ -z "${CHOICES_GROUPS_OFF+x}" ] || bash "$cfg" set macos_groups_off "$CHOICES_GROUPS_OFF" >/dev/null || return 1
  [ -z "${CHOICES_LAUNCHAGENTS_OFF+x}" ] || bash "$cfg" set launchagents_off "$CHOICES_LAUNCHAGENTS_OFF" >/dev/null || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    key="${line%%=*}"; val="${line#*=}"
    bash "$cfg" set "$key" "$val" >/dev/null || return 1
  done < <(printf '%s' "${CHOICES_BOOLS:-}")
}
