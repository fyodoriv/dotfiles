#!/bin/bash
# Doctor checks for git module

# ── Managed files & symlinks ──────────────────────────────────────────
check_managed "managed.gitconfig"       "$DOTFILES_DIR/dot_gitconfig.tmpl"      "$HOME/.gitconfig"
check_symlink "symlink.gitignore"      "$DOTFILES_DIR/home/gitignore_global"   "$HOME/.gitignore_global"
check_symlink "symlink.gitcommit"      "$DOTFILES_DIR/home/gitcommit_template" "$HOME/.gitcommit_template"
check_symlink "symlink.git_editor"     "$DOTFILES_DIR/home/git-editor"         "$HOME/.git-editor"

# ── Personal config bootstrap ────────────────────────────────────────
check "git.local_config" "\$HOME/.gitconfig.local exists (name + email)" \
  "[ -f \"\$HOME/.gitconfig.local\" ]" "" \
  'You: run cp -n "$(chezmoi source-path)/gitconfig.local.example" "$HOME/.gitconfig.local", then edit the example name and email.'
# no auto-fix — user must set their own name/email; instructions in gitconfig.local.example

# ~/.gitconfig is chezmoi-managed and holds no identity. A [user] section there
# is drift: chezmoi asks to overwrite it and the prompt fails without a TTY.
# --fix moves it to ~/.gitconfig.local (see lib/gitconfig-user-migrate.sh).
check "git.gitconfig_no_user" "managed ~/.gitconfig has no [user] section (identity lives in ~/.gitconfig.local)" \
  "source \"$DOTFILES_DIR/lib/gitconfig-user-migrate.sh\" && ! gitconfig_has_user_section \"\$HOME/.gitconfig\"" \
  "source \"$DOTFILES_DIR/lib/gitconfig-user-migrate.sh\" && gitconfig_user_migrate \"\$HOME/.gitconfig\" \"\$HOME/.gitconfig.local\""

check "git.user_name" "git user.name is set" \
  "[ -n \"\$(git -C /tmp config user.name 2>/dev/null)\" ]" "" \
  'You: inspect your Git configuration and $HOME/.gitconfig.local; if user.name is absent there, run git config --file "$HOME/.gitconfig.local" --add user.name "YOUR NAME"; otherwise correct the existing value yourself. Then ensure Git includes that file.'
check "git.user_email" "git user.email is set" \
  "[ -n \"\$(git -C /tmp config user.email 2>/dev/null)\" ]" "" \
  'You: inspect your Git configuration and $HOME/.gitconfig.local; if user.email is absent there, run git config --file "$HOME/.gitconfig.local" --add user.email "YOUR EMAIL"; otherwise correct the existing value yourself. Then ensure Git includes that file.'

# ── Split identity (work default + personal for github.com) ─────────
# Driven by the git_personal_enabled chezmoi prompt. When enabled,
# ~/.gitconfig.personal is chezmoi-managed and the includeIf block in
# ~/.gitconfig.local is maintained by run_onchange_after_git-personal-includeif.sh.tmpl.
_git_personal_enabled="$(chezmoi execute-template '{{ dig "git_personal_enabled" false . }}' 2>/dev/null || echo "false")"
if [ "$_git_personal_enabled" = "true" ]; then
  check_managed "managed.gitconfig_personal" "$DOTFILES_DIR/dot_gitconfig.personal.tmpl" "$HOME/.gitconfig.personal"
  check "git.personal_includeif_block" "\$HOME/.gitconfig.local has managed includeIf block for github.com" \
    "grep -qF '# BEGIN git-personal-includeif' \"\$HOME/.gitconfig.local\""
elif [ -f "$HOME/.gitconfig.personal" ]; then
  # Personal is disabled but the file lingers — flag it so the user notices drift.
  check "git.personal_disabled_but_file_exists" "\$HOME/.gitconfig.personal removed when git_personal_enabled=false" \
    "[ ! -f \"\$HOME/.gitconfig.personal\" ]"
fi

# ── Git config ───────────────────────────────────────────────────────
git_unsafe_add_aliases() {
  local alias_line alias_name alias_value
  git config --global --get-regexp '^alias\.' 2>/dev/null | while IFS= read -r alias_line; do
    alias_name="${alias_line%% *}"
    alias_value="${alias_line#* }"
    if printf '%s\n' "$alias_value" | grep -Eq '(^|[[:space:];|&])!?[[:space:]]*(git[[:space:]]+)?add[[:space:]]+(--[[:space:]]+)?(-A|--all|\.)([[:space:];|&]|$)'; then
      printf '%s\n' "$alias_name"
    fi
  done
}

check "git.pull_rebase"     "pull.rebase = true"          "[ \"\$(git config --global pull.rebase)\" = 'true' ]"          "git config --global pull.rebase true"
check "git.push_autosetup"  "push.autoSetupRemote = true" "[ \"\$(git config --global push.autoSetupRemote)\" = 'true' ]" "git config --global push.autoSetupRemote true"
check "git.pager_delta"     "core.pager = delta"          "git config --global core.pager | grep -q delta"                "command -v delta &>/dev/null && git config --global core.pager 'delta 2>/dev/null || less'"
check "git.rerere"          "rerere.enabled = true"       "[ \"\$(git config --global rerere.enabled)\" = 'true' ]"       "git config --global rerere.enabled true"
check "git.diff_algorithm"  "diff.algorithm = histogram"  "[ \"\$(git config --global diff.algorithm)\" = 'histogram' ]"  "git config --global diff.algorithm histogram"
check "git.fetch_prune"     "fetch.prune = true"          "[ \"\$(git config --global fetch.prune)\" = 'true' ]"          "git config --global fetch.prune true"
check "git.rebase_autostash" "rebase.autoStash = true"    "[ \"\$(git config --global rebase.autoStash)\" = 'true' ]"     "git config --global rebase.autoStash true"
check "git.fsmonitor_off"   "core.fsmonitor = false"      "[ \"\$(git config --global core.fsmonitor)\" = 'false' ]"      "git config --global core.fsmonitor false"
check "git.splitindex_off"  "core.splitIndex not set"     "[ -z \"\$(git config --global core.splitIndex)\" ]"            "git config --global --unset core.splitIndex 2>/dev/null"
check "git.maintenance_auto" "maintenance.auto = true"    "[ \"\$(git config --global maintenance.auto)\" = 'true' ]"     "git config --global maintenance.auto true"
check "git.safe_aliases"    "global git aliases avoid add-all staging" "[ -z \"\$(git_unsafe_add_aliases)\" ]"

# Git's own maintenance scheduler replaces bin/git-maintain (#1214).
_git_maintenance_setting="$(chezmoi execute-template '{{ dig "git_maintenance" true . }}' 2>/dev/null || echo "true")"
case "$_git_maintenance_setting:${DOTFILES_GIT_MAINTENANCE:-true}" in
  false:*|*:0|*:false) _git_maintenance_on=false ;;
  *) _git_maintenance_on=true ;;
esac
if ! $_git_maintenance_on || [ ! -x "$DOTFILES_DIR/bin/dotfiles-git-maintenance" ]; then
  if declare -F skipped >/dev/null && ! $LIST_MODE; then
    skipped "git maintenance disabled or dotfiles-git-maintenance not installed"
  fi
else
  check "git.maintenance_scheduler" "repos registered for git maintenance and Git's scheduler loaded" \
    "\"$DOTFILES_DIR/bin/dotfiles-git-maintenance\" --check >/dev/null 2>&1" \
    "\"$DOTFILES_DIR/bin/dotfiles-git-maintenance\" >/dev/null 2>&1"
fi
unset _git_maintenance_setting _git_maintenance_on

# Register the driver in the machine-local include. Repositories opt in with attributes.
if ! $LIST_MODE && ! command -v mergiraf >/dev/null 2>&1; then
  check_advisory "git.mergiraf" "Mergiraf is an optional Git merge driver" "false" \
    'On macOS, run brew install mergiraf, then dotfiles doctor --module git --fix.'
elif ! $LIST_MODE && { [ ! -f "$HOME/.gitconfig.local" ] ||
  ! git config --global --includes --path --get-all include.path |
    grep -Fxq -- "$HOME/.gitconfig.local"; }; then
  check_advisory "git.mergiraf" "Mergiraf needs the machine-local Git config" "false" \
    'Set up the included ~/.gitconfig.local as described in the onboarding guide, then run dotfiles doctor --module git --fix.'
else
  _mergiraf_driver='mergiraf merge --git %O %A %B -s %S -x %X -y %Y -p %P -l %L'
  check "git.mergiraf" "Mergiraf is registered as a Git merge driver" \
    "[ \"\$(git config --global --includes --get merge.mergiraf.name)\" = 'mergiraf' ] &&
     [ \"\$(git config --global --includes --get merge.mergiraf.driver)\" = '$_mergiraf_driver' ] &&
     [ \"\$(git config --global --includes --get merge.mergiraf.recursive)\" = 'binary' ]" \
    "git config --file \"\$HOME/.gitconfig.local\" --replace-all merge.mergiraf.name mergiraf &&
     git config --file \"\$HOME/.gitconfig.local\" --replace-all merge.mergiraf.driver '$_mergiraf_driver' &&
     git config --file \"\$HOME/.gitconfig.local\" --replace-all merge.mergiraf.recursive binary"
  unset _mergiraf_driver
fi

# ── File permissions ─────────────────────────────────────────────────
check "git.safe_guard" "git-safe is executable" "[ -x \"$DOTFILES_DIR/bin/git-safe\" ]" "chmod +x \"$DOTFILES_DIR/bin/git-safe\""

# ── Dynamic checks (require runtime logic) ───────────────────────────
check "git.hooks_path" "git hooksPath points to dotfiles" \
  "[ \"\$(git -C /tmp config core.hooksPath 2>/dev/null)\" = \"${DOTFILES_LINK_DIR:-$DOTFILES_DIR}/git-hooks\" ]" \
  "git config -f ~/.gitconfig.local core.hooksPath \"${DOTFILES_LINK_DIR:-$DOTFILES_DIR}/git-hooks\""

# A LOCAL core.hooksPath in the dotfiles checkout silently overrides the global
# value above — a repo relocation or `lefthook install --force` can leave it
# pointing at a stale/non-existent dir, disabling the commit-msg + pre-commit
# backstops in THIS repo (the check above reads global via /tmp and stays green).
# Unset it so the global git-hooks/ apply. Auto-fixed by `dotfiles-doctor --fix`.
check "git.hooks_path_no_local_override" "dotfiles repo has no stale local core.hooksPath override" \
  "[ -z \"\$(git -C \"$DOTFILES_DIR\" config --local --get core.hooksPath 2>/dev/null)\" ]" \
  "git -C \"$DOTFILES_DIR\" config --local --unset core.hooksPath 2>/dev/null"

# ── Hook integrity (rule-#10 deterministic gate) ─────────────────────
# Defends against transitive `lefthook install` overwriting our git-hooks/*
# from a sister repo's pnpm install (root cause of the 2026-05-20 leak —
# 8 commits with @company.example authors reached personal/main because PR #59
# silently swapped pre-{commit,push} for a /tmp/<gate>/.../lefthook
# stub during a sister-repo install, no commit involved).
#
# Approach: compare each canonical hook's working-tree blob SHA against
# its HEAD tree-entry SHA. Mismatch → file was modified outside git
# tracking (or there's an uncommitted intentional edit; commit it first).
# The check uses git's own hash-object so it's identical to what git's
# index would record; no separate SHA registry to drift.
#
# Why this approach (vs `lib/canonical-hook-sha.txt`): a separate SHA file
# would itself need to be kept in sync with the hooks — drift between them
# silently breaks the gate. HEAD's tree entry is the SAME canonical state
# git already tracks; updating a hook via PR updates its tree entry
# automatically. One source of truth.
#
# --fix mode restores via `git checkout HEAD -- git-hooks/<name>`. This
# is scoped to a single file (not `git checkout .`), so it doesn't fall
# under the multi-agent "never reset" rule — but it WILL discard a
# legitimate uncommitted hook edit. If you're intentionally editing a
# hook, commit it first, then re-run doctor.
#
# The canonical list is derived from `git ls-tree HEAD -- git-hooks/`:
# whatever's tracked at HEAD is what we expect on disk. Untracked local
# hooks (e.g. machine-specific post-commit shims) are out of scope — they're per-machine setup, not the
# canonical leak-gate layer.
while IFS= read -r _hook_path; do
  [ -z "$_hook_path" ] && continue
  _hook="${_hook_path#git-hooks/}"
  _head_sha="$(git -C "$DOTFILES_DIR" ls-tree HEAD -- "$_hook_path" 2>/dev/null | awk '{print $3}')"
  check "git.hook_integrity.$_hook" \
    "git-hooks/$_hook matches HEAD blob (no transitive overwrite)" \
    '[ -n "$_head_sha" ] && [ -f "$DOTFILES_DIR/$_hook_path" ] &&
     [ "$_head_sha" = "$(git -C "$DOTFILES_DIR" hash-object "$_hook_path" 2>/dev/null)" ]' \
    "git -C '$DOTFILES_DIR' checkout HEAD -- '$_hook_path'"
done < <(git -C "$DOTFILES_DIR" ls-tree --name-only HEAD -- git-hooks/ 2>/dev/null)
unset _hook _hook_path _head_sha
# Scan repos for fsmonitor enabled + worktrees (index corruption risk)
REPOS_DIR="${DOTFILES_REPOS_DIR:-$HOME/apps}"
if [ -d "$REPOS_DIR" ]; then
for repo_dir in "$REPOS_DIR"/*/; do
  [ ! -d "$repo_dir/.git" ] && continue
  repo_name="$(basename "$repo_dir")"
  worktree_count=$(git -C "$repo_dir" worktree list 2>/dev/null | wc -l | tr -d ' ')
  if [ "$worktree_count" -gt 1 ]; then
    check "git.worktree_fsmon.$repo_name" \
      "$repo_name: fsmonitor off (${worktree_count} worktrees)" \
      '[ "$(git -C "$repo_dir" config --local core.fsmonitor 2>/dev/null)" = false ]' \
      "git -C \"$repo_dir\" config core.fsmonitor false"
  fi
done
fi

# ── Sister-repo lefthook clobber prevention ───────────────────────────
# A sister repo's `pnpm install` runs lefthook, which installs into git's
# core.hooksPath. dotfiles wires hooksPath GLOBALLY (dot_gitconfig.tmpl),
# so a sister repo's lefthook clobbers the shared privacy hooks — renaming
# pre-{commit,push} to *.old and dropping stubs — silently disabling the
# no-leak contract until repair (git.hook_integrity self-heals, but only
# after the fact). Prevention: any sister repo that bundles its OWN
# lefthook binary should set a LOCAL core.hooksPath so its lefthook
# installs into the repo, not the shared dir. Guarded on a local lefthook
# binary so a repo is never left hook-less; dotfiles is excluded (it owns
# the global path — see git.hooks_path_no_local_override above).
for _lh_repo in "$REPOS_DIR"/*/ "$REPOS_DIR"/tooling/*/; do
  _lh_rp="${_lh_repo%/}"
  [ -d "$_lh_rp/.git" ] || continue
  [ "$_lh_rp" = "$DOTFILES_DIR" ] && continue
  { [ -f "$_lh_rp/lefthook.yml" ] || [ -f "$_lh_rp/lefthook.yaml" ]; } || continue
  [ -x "$_lh_rp/node_modules/.bin/lefthook" ] || continue
  _lh_name="$(basename "$_lh_rp")"
  check "git.lefthook_local_hookspath.$_lh_name" \
    "$_lh_name: lefthook uses a LOCAL core.hooksPath (won't clobber dotfiles' global hooks)" \
    '[ -n "$(git -C "$_lh_rp" config --local --get core.hooksPath 2>/dev/null)" ]' \
    "git -C \"$_lh_rp\" config --local core.hooksPath .git/hooks && ( cd \"$_lh_rp\" && \"$_lh_rp/node_modules/.bin/lefthook\" install >/dev/null 2>&1 )"
done
unset _lh_repo _lh_rp _lh_name

if command -v gh &>/dev/null; then
  # This lazy snapshot belongs to one module run; clear its output after checks.
  _git_gh_auth_snapshot_ready=false
  _git_gh_auth_snapshot_output=""
  _git_gh_auth_snapshot_status=1
  _git_gh_capture_auth() {
    if ${FIX_MODE:-false} || ! $_git_gh_auth_snapshot_ready; then
      _git_gh_auth_snapshot_status=0
      _git_gh_auth_snapshot_output="$(gh auth status -h github.com --active 2>&1)" \
        || _git_gh_auth_snapshot_status=$?
      _git_gh_auth_snapshot_ready=true
    fi
  }
  _git_gh_authenticated() {
    _git_gh_capture_auth
    return "$_git_gh_auth_snapshot_status"
  }
  _git_gh_has_scope() {
    _git_gh_capture_auth
    # Preserve the original producer status when the caller enables pipefail.
    (printf '%s\n' "$_git_gh_auth_snapshot_output"; exit "$_git_gh_auth_snapshot_status") | awk -v target="$1" '
      function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
      BEGIN { single = sprintf("%c", 39); double = sprintf("%c", 34) }
      /^[[:space:]]*(-[[:space:]]*)?Token scopes:/ {
        lines++
        value = $0
        sub(/^[[:space:]]*(-[[:space:]]*)?Token scopes:[[:space:]]*/, "", value)
        if (value == "" || value ~ /,[[:space:]]*$/) bad = 1
        count = split(value, tokens, ",")
        for (i = 1; i <= count; i++) {
          token = trim(tokens[i])
          first = substr(token, 1, 1)
          if (first == single || first == double) {
            if (length(token) < 2 || substr(token, length(token), 1) != first) bad = 1
            else token = substr(token, 2, length(token) - 2)
          }
          if (token !~ /^[[:alnum:]_:-]+$/ || index(token, single) || index(token, double)) bad = 1
          if (token == target) found = 1
        }
      }
      END { if (lines == 1 && !bad && found) exit 0; exit 1 }
    '
  }
  check "git.gh_protocol"       "gh CLI uses SSH protocol"    "[ \"\$(gh config get git_protocol 2>/dev/null)\" = 'ssh' ]"    "gh config set git_protocol ssh 2>/dev/null"
  check "git.gh_auth" "gh authenticated to github.com" \
    "_git_gh_authenticated" "" \
    "You: in Terminal run gh auth login -h github.com and complete sign-in. If --active is unsupported, upgrade gh first."
  # bin/pr creates private PRs. HTTPS pushes through gh auth git-credential
  # also need workflow when the branch changes workflow files.
  _scopes="repo"
  [ "${GH_ADMIN_SCOPES:-false}" = "true" ] && _scopes="$_scopes workflow"
  for _scope in $_scopes; do
    check "git.gh_scope.$_scope" "gh token has $_scope scope" \
      "_git_gh_has_scope '$_scope'" "" \
      "gh cannot confirm $_scope. You: check gh auth status -h github.com --active in Terminal. If missing, run gh auth refresh -h github.com -s $_scope and authorize it."
  done
  unset _scope _scopes _git_gh_auth_snapshot_ready _git_gh_auth_snapshot_output _git_gh_auth_snapshot_status
  # A stored GITHUB_TOKEN overrides the keyring, so a stale one breaks gh with
  # HTTP 401. Stale means: the token fails while the keyring login works.
  _git_gh_env_token_stale() {
    [ -n "$1" ] || return 1
    ( unset GH_TOKEN; export GITHUB_TOKEN="$1"; gh auth status -h github.com ) >/dev/null 2>&1 && return 1
    ( unset GITHUB_TOKEN GH_TOKEN; gh auth status -h github.com ) >/dev/null 2>&1
  }
  check "git.gh_env_token" "GITHUB_TOKEN is unset or valid (remove the export from ~/.zshenv.secrets and use gh auth login)" \
    "! _git_gh_env_token_stale \"\${GITHUB_TOKEN:-}\""
  if command -v launchctl &>/dev/null; then
    check "git.gh_launchctl_token" "launchctl GITHUB_TOKEN is unset or valid (GUI apps inherit it)" \
      "! _git_gh_env_token_stale \"\$(launchctl getenv GITHUB_TOKEN 2>/dev/null)\"" \
      "launchctl unsetenv GITHUB_TOKEN"
  fi
fi

# ── Enterprise hooks ─────────────────────────────────────────────────
if [ "$IS_ENTERPRISE" = "true" ]; then
  check "git.hooks_executable" "git hooks are executable" \
    "[ -x \"$DOTFILES_DIR/git-hooks/commit-msg\" ] && [ -x \"$DOTFILES_DIR/git-hooks/pre-commit\" ] && [ -x \"$DOTFILES_DIR/git-hooks/pre-push\" ]" \
    "chmod +x \"$DOTFILES_DIR/git-hooks/commit-msg\" \"$DOTFILES_DIR/git-hooks/pre-commit\" \"$DOTFILES_DIR/git-hooks/pre-push\""
fi

# ── Privacy contract ─────────────────────────────────────────────────
# These checks enforce the SECURITY.md no-leak contract. They run on every
# machine: GitHub.com is canonical, so every push must pass the hooks.
# Self-test the pre-commit + pre-push hooks so we catch breakage
# before it lets a leak through.
check "git.pre_commit_hook_works" \
  "pre-commit hook self-test passes (no-leak contract layer L1)" \
  "[ -x \"$DOTFILES_DIR/git-hooks/pre-commit\" ] && bash \"$DOTFILES_DIR/git-hooks/pre-commit\" --self-test >/dev/null 2>&1" \
  "ls -l \"$DOTFILES_DIR/git-hooks/pre-commit\"  # expect executable, real bash script (not lefthook stub)"

check "git.pre_push_hook_works" \
  "pre-push hook self-test passes (no-leak contract layer L2)" \
  "[ -x \"$DOTFILES_DIR/git-hooks/pre-push\" ] && bash \"$DOTFILES_DIR/git-hooks/pre-push\" --self-test >/dev/null 2>&1" \
  "ls -l \"$DOTFILES_DIR/git-hooks/pre-push\""

if [ -f "$DOTFILES_DIR/lib/oss-readiness.sh" ]; then
  # shellcheck source=../../lib/oss-readiness.sh
  source "$DOTFILES_DIR/lib/oss-readiness.sh"
  oss_readiness_load_private_env dotfiles >/dev/null 2>&1 || true
  check "git.private_patterns_compile" \
    "Configured private reference and email patterns compile" \
    "oss_readiness_check_private_patterns" "" \
    "Check the regular expressions in the local oss-readiness.env file. See SECURITY.md."
fi

if [ -n "${OSS_READINESS_PRIVATE_EMAIL_PATTERN:-}" ]; then
  _git_email=$(git -C "$DOTFILES_DIR" config user.email 2>/dev/null || echo "")
  printf -v _git_public_repo '%q' "$DOTFILES_DIR"
  check "git.user_email_is_public_safe" \
    "git user.email does not match the configured private-email pattern" \
    "oss_readiness_email_is_safe \"$_git_email\"" "" \
    "You: inspect this checkout's Git identity and choose a public-safe email, then run git -C $_git_public_repo config --local user.email \"YOUR PUBLIC EMAIL\". See SECURITY.md."
  unset _git_email _git_public_repo
fi

# ── Xcode CLT license (needs user action) ────────────────────────────
# An unaccepted license silently breaks git, python3, clang and make.
# Accepting needs sudo, so the fix command is empty on purpose: doctor
# --fix must never run it. The operator runs it by hand.
# shellcheck source=../../lib/xcode-license.sh
source "$DOTFILES_DIR/lib/xcode-license.sh"
check "git.xcode_license" \
  "Xcode CLT license accepted (if not, run: sudo xcodebuild -license accept)" \
  "dotfiles_xcode_license_accepted" \
  ""
