#!/bin/bash
# Doctor checks for workflow module

# shellcheck source=../../lib/launchagent-preferences.sh
source "$DOTFILES_DIR/lib/launchagent-preferences.sh"
# shellcheck source=../../lib/self-reload.sh
source "$DOTFILES_DIR/lib/self-reload.sh"
export -f launchagent_retired _self_reload_dir self_reload_is_self self_reload_defer self_reload_claim

# Inspect the installed paths, including binary plists. Jobs often send both
# streams to one file. Read metadata only and report each file once.
_wf_large_job_logs() {
  python3 - "$HOME/Library/LaunchAgents" "${DOTFILES_LAUNCH_DAEMONS:-/Library/LaunchDaemons}" <<'PY'
import plistlib
import stat
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

seen = set()
large = []
for directory in sys.argv[1:]:
    for plist in sorted(Path(directory).glob("com.dotfiles.*.plist")):
        try:
            with plist.open("rb") as stream:
                job = plistlib.load(stream)
        except (OSError, ValueError, ExpatError, plistlib.InvalidFileException):
            continue
        if not isinstance(job, dict):
            continue
        for key in ("StandardOutPath", "StandardErrorPath"):
            name = job.get(key)
            if not isinstance(name, str) or not name.startswith("/"):
                continue
            try:
                info = Path(name).stat()
            except (OSError, ValueError):
                continue
            identity = info.st_dev, info.st_ino
            if identity in seen or not stat.S_ISREG(info.st_mode) or info.st_size <= 100_000_000:
                continue
            seen.add(identity)
            size = f"{info.st_size / 1_000_000:.6f}".rstrip("0").rstrip(".")
            large.append(f"{name} ({size} MB)")
print(", ".join(large))
PY
}

_wf_log_warning=""
if ! ${LIST_MODE:-false}; then
  _wf_log_warning="$(_wf_large_job_logs)" || _wf_log_warning="could not inspect job logs"
fi
check_advisory "launchagents.log_sizes" \
  "Managed launchd logs over 100 MB: ${_wf_log_warning:-none}" \
  '[ -z "$_wf_log_warning" ]' \
  "Review the named logs and fix repeated errors. Trim open logs in place."

# ── One LaunchAgent per job ───────────────────────────────────────────
# A legacy or hand-installed copy of a managed agent runs the job twice.
# `dotfiles apply` removes the copies that lib/launchagent-duplicates.sh
# proves are duplicates; the same-name twins below need a human look.
if [ -f "$DOTFILES_DIR/lib/launchagent-duplicates.sh" ]; then
  # shellcheck source=../../lib/launchagent-duplicates.sh
  source "$DOTFILES_DIR/lib/launchagent-duplicates.sh"
  # dotfiles-doctor runs each fix in a new process (bash -c).
  export -f launchagent_argv launchagent_duplicates launchagent_remove_duplicates
  check "launchagents.no_duplicate_jobs" "no LaunchAgent duplicates a managed dotfiles job" \
    "[ -z \"\$(launchagent_duplicates \"\$HOME/Library/LaunchAgents\" \"$DOTFILES_DIR\")\" ]" \
    "launchagent_remove_duplicates \"\$HOME/Library/LaunchAgents\" \"$DOTFILES_DIR\""
  check_advisory "launchagents.no_same_name_twins" "no other LaunchAgent shares a managed agent's name" \
    "[ -z \"\$(launchagent_suffix_twins \"\$HOME/Library/LaunchAgents\")\" ]" \
    "compare each twin that launchagent_suffix_twins lists with its com.dotfiles job; only when both run the same job, launchctl bootout and delete the twin. A different job that shares the name is fine: skip with dotfiles doctor --skip launchagents.no_same_name_twins"
fi

# LaunchAgents — check the jobs enabled in chezmoi and launchd.
launchagent_read_preferences || true
launchagent_read_disabled

check "launchagents.preferences_readable" \
  "chezmoi schedule settings can be read (run chezmoi doctor, then rerun dotfiles doctor)" \
  "[ '${LAUNCHAGENT_PREFERENCES_READABLE:-true}' != false ]" ""

# A retired label must never come back, as a plist on disk or a loaded job.
_wf_retired_jobs() {
  local plist name loaded=""
  for plist in "$HOME"/Library/LaunchAgents/*.plist; do
    [ -f "$plist" ] || continue
    name="$(basename "$plist" .plist)"
    launchagent_retired "$name" && printf '%s\n' "$name"
  done
  loaded="$(launchctl list 2>/dev/null | awk 'NR > 1 { print $3 }' || true)"
  while IFS= read -r name; do
    [ -n "$name" ] && launchagent_retired "$name" && printf '%s\n' "$name"
  done <<< "$loaded"
  return 0
}

_wf_remove_retired_jobs() {
  local name domain rc=0
  domain="gui/$(id -u)"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    launchagent_remove_retired launchctl "$domain" "$name" || rc=1
  done < <(_wf_retired_jobs | sort -u)
  return "$rc"
}

export -f launchagent_backup_plist launchagent_wait_for_bootout launchagent_has_keepawake_cleanup \
  launchagent_remove_retired _wf_retired_jobs _wf_remove_retired_jobs
check "launchagents.no_retired_jobs" \
  "no retired LaunchAgent is installed or loaded (next: dotfiles-launchagent-drift --fix or dotfiles doctor --fix --module workflow)" \
  "[ -z \"\$(_wf_retired_jobs)\" ]" \
  "_wf_remove_retired_jobs"

# An installed plist that differs from what its template renders now was
# written by an older version, and the apply that just ran did not upgrade it
# (#1424). The fix runs the LaunchAgent installer again, from the applied
# checkout only.
if [ -x "$DOTFILES_DIR/bin/dotfiles-background-parity" ]; then
  check "launchagents.no_stale_plists" \
    "no installed LaunchAgent is older than its template (next: dotfiles doctor --fix --module workflow)" \
    "bash '$DOTFILES_DIR/bin/dotfiles-background-parity' --stale" \
    "source '$DOTFILES_DIR/lib/dotfiles-source-dir.sh' && dotfiles_is_applied_checkout '$DOTFILES_DIR' && chezmoi execute-template --source '$DOTFILES_DIR' < '$DOTFILES_DIR/.chezmoiscripts/run_onchange_launchagents.sh.tmpl' | bash"
fi

for plist in "$HOME"/Library/LaunchAgents/com.dotfiles.*.plist; do
  [ ! -f "$plist" ] && continue
  name="$(basename "$plist" .plist)"
  launchagent_retired "$name" && continue
  launchagent_preference_unknown "$name" && continue
  if launchagent_preference_off "$name" || launchagent_disabled "$name"; then
    $LIST_MODE || skipped "$name is off on purpose"
    continue
  fi
  short="${name#com.dotfiles.}"
  agent_id="agent.$short"
  agent_desc="$short agent active"
  agent_test="launchctl list 2>/dev/null | grep -q '$name'"
  agent_fix="launchctl load \"\$HOME/Library/LaunchAgents/$name.plist\" 2>/dev/null"

  # Core option chrome.dock_guard false (with a headed purpose Chrome) turns
  # the Dock guard off on purpose; checking and reloading it would fight the
  # overlay that turned it off (#300).
  if [ "$short" = "chrome-dock-guard" ] && [ -f "$DOTFILES_DIR/lib/chrome-purpose-options.sh" ]; then
    # shellcheck source=../../lib/chrome-purpose-options.sh
    source "$DOTFILES_DIR/lib/chrome-purpose-options.sh"
    _wf_opt() { if declare -F plugin_option >/dev/null; then plugin_option "$1" 2>/dev/null || echo "$2"; else echo "$2"; fi; }
    if ! chrome_dock_guard_enabled "${DOTFILES_CHROME_DOCK_GUARD:-$(_wf_opt chrome.dock_guard true)}" \
      "${DOTFILES_CHROME_PURPOSE_HEADED:-$(_wf_opt chrome.purpose_headed false)}"; then
      $LIST_MODE || skipped "chrome-dock-guard agent off on purpose (core option chrome.dock_guard)"
      continue
    fi
  fi
  # Endpoint policy intentionally unloads this Node-backed job while the
  # Node.js Foundation publisher remains blocked. Report that safe mode as a
  # skip instead of treating the expected unloaded state as drift.
  if [ "$short" = "dotfiles-upgrade" ] \
    && [ "${DOTFILES_ALLOW_BLOCKED_NODE_PUBLISHER:-0}" != "1" ] \
    && [ -f "$HOME/.local/state/dotfiles/endpoint-node-publisher-blocked" ]; then
    if [ -n "${_known_ids+x}" ]; then
      check "$agent_id" "$agent_desc" "$agent_test" "$agent_fix"
    elif $LIST_MODE; then
      printf "  %-45s %s\n" "$agent_id" "dotfiles-upgrade agent disabled while Node.js publisher is blocked"
    else
      skipped "dotfiles-upgrade agent disabled while Node.js publisher is blocked"
    fi
    continue
  fi

  check "$agent_id" "$agent_desc" "$agent_test" "$agent_fix"
  if [ "$short" = agent-history ]; then
    check_advisory "disk.agent_history" "agent_history_days weekly pack missed fewer than two Sundays" \
      "'$DOTFILES_DIR/bin/agent-history' --check-weekly" \
      "check agentsview serve status, its index and the counts in agent-history.log"
  fi
done

# Spotlight exclusions. The marker alone proves nothing: some macOS versions
# index a marked dir anyway, so the check also probes the index
# (lib/spotlight-probe.sh). The fix writes the marker; when Spotlight still
# indexes the dir, the fix fails and the description names the manual step.
# shellcheck source=../../lib/spotlight-probe.sh
source "$DOTFILES_DIR/lib/spotlight-probe.sh"
for dir in "${DOTFILES_REPOS_DIR:-$HOME/apps}" "$HOME/.nvm" "$HOME/.gradle" "$HOME/.cache" "$HOME/.npm" "$HOME/.yarn" "$HOME/.docker" "$HOME/.pyenv" "$HOME/.local" "$HOME/.config" "$HOME/Library/Caches"; do
  [ ! -d "$dir" ] && continue
  local_name="$(basename "$dir")"
  check "spotlight.$local_name" "$dir out of the Spotlight index (if still indexed, you: System Settings → Spotlight → Search Privacy → add this folder)" \
    "[ -f '$dir/.metadata_never_index' ] && spotlight_dir_unindexed '$dir'" \
    "touch '$dir/.metadata_never_index' 2>/dev/null && source '$DOTFILES_DIR/lib/spotlight-probe.sh' && spotlight_dir_unindexed '$dir'"
done

# Agent worktrees: a `.metadata_never_index` marker does not stop Spotlight
# there, a `.noindex` folder name does (lib/agent-worktrees-noindex.sh).
if [ -f "$DOTFILES_DIR/lib/agent-worktrees-noindex.sh" ]; then
  # shellcheck source=../../lib/agent-worktrees-noindex.sh
  source "$DOTFILES_DIR/lib/agent-worktrees-noindex.sh"
  # dotfiles-doctor runs each fix in a new process (bash -c).
  export -f agent_worktrees_dir agent_worktrees_noindexed agent_worktrees_noindex_fix
  # Core option spotlight.exclude_worktrees (default true; issue #145):
  # a company plugin may turn it off, for example when MDM owns Spotlight.
  _wf_exclude_worktrees=true
  if declare -F plugin_option >/dev/null; then
    _wf_exclude_worktrees="$(plugin_option spotlight.exclude_worktrees 2>/dev/null || echo true)"
  fi
  if [ "$_wf_exclude_worktrees" = false ]; then
    skipped "agent worktrees left in the Spotlight index (option spotlight.exclude_worktrees: false)"
  elif [ -d "$(dirname "$(agent_worktrees_dir)")" ]; then
    check "spotlight.agent_worktrees" "$(agent_worktrees_dir) is a symlink to a Spotlight-skipped .noindex folder" \
      "agent_worktrees_noindexed" \
      "agent_worktrees_noindex_fix" \
      "You: run dotfiles doctor --module workflow --fix. If blocked, inspect $(agent_worktrees_dir) and its .noindex sibling in Finder. Back up both, move the conflicting file or link aside, keep the active folder at the original path, then rerun dotfiles doctor --module workflow --fix."
  fi
  unset _wf_exclude_worktrees
fi

# Secrets-in-zshrc check removed — covered by security module (dotfiles audit)

# ── Free disk space ───────────────────────────────────────────────────
# AI agents filled a 926 GB disk with scratch copies and build output in
# about a week (2026-11-07). com.dotfiles.agent-scratch-prune removes the
# safe part every 6 hours; this check warns when the disk is still low.
check_advisory "disk.free_space" "the home volume has at least 10% free space" \
  "[ \"\$(df -k \"\$HOME\" | awk 'NR==2{print int(\$4*100/\$2)}')\" -ge 10 ]" \
  "run: $DOTFILES_DIR/bin/agent-scratch-prune --dry-run, then without --dry-run; then look at large folders with: du -sh ~/.cache/* ~/.local/state/* ~/.codex/* ~/.ollama 2>/dev/null | sort -h | tail"

# ── Agent worktree count ──────────────────────────────────────────────
# On 2026-12-01 repos under ~/apps held 567 agent worktrees and the disk
# had 1.6 GB free. agent-scratch-prune removes the clean, pushed, idle
# ones; this check warns when more than 40 are still registered.
_wf_repo_worktree_count() {
  local root repo orca_root n=0
  local roots=("$HOME/apps" "$HOME/apps/tooling")
  if [ -n "${AGENT_SCRATCH_REPO_ROOTS+x}" ]; then
    read -r -a roots <<< "${AGENT_SCRATCH_REPO_ROOTS//$'\n'/ }"
  fi
  # shellcheck source=../../lib/repo-worktrees.sh
  source "$DOTFILES_DIR/lib/repo-worktrees.sh"
  orca_root="$(orca_workspaces_root)"
  for root in ${roots[@]+"${roots[@]}"}; do
    for repo in "$root"/*; do
      [ -d "$repo/.git" ] && [ ! -L "$repo" ] || continue
      while IFS= read -r -d '' _; do
        n=$((n + 1))
      done < <(agent_repo_worktrees "$repo" "$orca_root")
    done
  done
  echo "$n"
}
check_advisory "disk.repo_worktrees" "repos under ~/apps hold at most 40 agent worktrees" \
  "[ \"\$(_wf_repo_worktree_count)\" -le 40 ]" \
  "run: $DOTFILES_DIR/bin/agent-scratch-prune --dry-run, then without --dry-run; it keeps dirty, unpushed and recently used worktrees"
