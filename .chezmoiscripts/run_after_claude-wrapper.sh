#!/bin/bash
# Install a ~/bin/claude wrapper that strips ANTHROPIC_MODEL before exec.
#
# WHY ~/bin/ instead of ~/.local/bin/:
#   claude update overwrites ~/.local/bin/claude with a new symlink on every update,
#   which would destroy a wrapper placed there. ~/bin/ comes before ~/.local/bin/ in
#   PATH (set by zshrc) so this wrapper takes precedence and survives updates.
#
# The wrapper defensively strips leaked ANTHROPIC_MODEL values so Claude Code
# uses its own configured model selection.
# Runs after every chezmoi apply. Idempotent.
# A ~/bin/claude that dotfiles did not write is kept. --replace replaces it
# and keeps a copy next to it.
set -euo pipefail

WRAPPER="$HOME/bin/claude"
REAL_CLAUDE="$HOME/.local/bin/claude"

# Skip if claude isn't installed
if [ ! -e "$REAL_CLAUDE" ]; then
  exit 0
fi

# Ensure ~/bin exists
mkdir -p "$HOME/bin"

# A forward link from ~/bin/claude to the CLI is safe to replace. Walk
# the other direction to catch a CLI that would exec the new wrapper.
cli="$REAL_CLAUDE"
while [ -L "$cli" ]; do
  if [[ ${cli##*/} == claude && ${cli%/*} -ef "$HOME/bin" ]]; then
    echo "refusing to install Claude wrapper: the CLI links back to ~/bin/claude" >&2
    exit 1
  fi
  target="$(readlink "$cli")"
  [[ "$target" == /* ]] || target="${cli%/*}/$target"
  cli="$target"
done
if [[ ! -L "$WRAPPER" && "$cli" -ef "$WRAPPER" ]]; then
  echo "refusing to install Claude wrapper: ~/bin/claude is the real CLI" >&2
  exit 1
fi

# A file that dotfiles did not write belongs to the person. A link that ends
# at the CLI holds nothing of theirs.
_src="${CHEZMOI_SOURCE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
_keep_copy=false
if { [ -e "$WRAPPER" ] || [ -L "$WRAPPER" ]; } && [ ! -d "$WRAPPER" ] \
  && ! { [ -L "$WRAPPER" ] && [ "$WRAPPER" -ef "$REAL_CLAUDE" ]; } \
  && { [ -L "$WRAPPER" ] || ! grep -q 'Managed by dotfiles' "$WRAPPER"; }; then
  if [ "${1:-}" != --replace ]; then
    echo "○ kept your own ~/bin/claude (dotfiles did not write it)."
    echo "  To replace it (a copy is kept), run: bash '$_src/.chezmoiscripts/run_after_claude-wrapper.sh' --replace"
    exit 0
  fi
  _keep_copy=true
fi

# claude_permissions: keep → the wrapper adds no --permission-mode.
# chezmoi runs scripts from a temp copy, so find the pin script in the source dir.
_pin_script="$_src/.chezmoiscripts/run_after_claude-settings-model.sh"
PERMISSIONS_MODE="$(bash "$_pin_script" --print-permissions 2>/dev/null || true)"
[ "$PERMISSIONS_MODE" = "keep" ] || PERMISSIONS_MODE="manage"

# Skip if wrapper is already correct
if [ ! -L "$WRAPPER" ] && [ -f "$WRAPPER" ] \
  && grep -q "unset ANTHROPIC_MODEL" "$WRAPPER" 2>/dev/null \
  && grep -q "default-name-from-cwd" "$WRAPPER" 2>/dev/null \
  && grep -q "default-permission-mode-bypass" "$WRAPPER" 2>/dev/null \
  && grep -q "remote-control-default-mode" "$WRAPPER" 2>/dev/null \
  && grep -q "Tag: permissions-mode=$PERMISSIONS_MODE\$" "$WRAPPER" 2>/dev/null \
  && ! grep -q "inaccessible on Enterprise accounts" "$WRAPPER" 2>/dev/null; then
  exit 0
fi

# Render beside the destination so the final rename replaces a symlink
# without opening its target or exposing a partially written wrapper.
tmp="$(mktemp "$HOME/bin/.claude.XXXXXX")"
trap 'rm -f "$tmp"' EXIT
sed "s/@@PERMISSIONS_MODE@@/$PERMISSIONS_MODE/g" > "$tmp" << 'WRAPPER_EOF'
#!/bin/bash
# claude wrapper — strips ANTHROPIC_MODEL so Claude Code uses its own model
# selection, defaults --permission-mode to bypassPermissions, and defaults
# --name to "[<folder-basename>]" so the cwd shows in the terminal title (per
# `claude --help`: "shown in the prompt box, /resume picker, and terminal title").
#
# Lives in ~/bin/ (before ~/.local/bin in PATH) so claude update cannot
# overwrite it. Managed by dotfiles — do not edit directly.

REAL_CLAUDE="$HOME/.local/bin/claude"

unset ANTHROPIC_MODEL

# claude_permissions from dotfiles (manage adds bypassPermissions; keep adds nothing).
# Tag: permissions-mode=@@PERMISSIONS_MODE@@
_permissions_mode="@@PERMISSIONS_MODE@@"

# Put the safe default after the verb. An explicit mode or reattachment
# keeps the caller's choice or the existing session's mode.
# Tag: remote-control-default-mode
case "${1:-}" in
  rc|remote-control)
    _verb="$1"
    shift
    for _arg in "$@"; do
      case "$_arg" in
        --permission-mode|--permission-mode=*|-c|--continue|--session-id|--session-id=*)
          exec "$REAL_CLAUDE" "$_verb" "$@"
          ;;
      esac
    done
    exec "$REAL_CLAUDE" "$_verb" --permission-mode default "$@"
    ;;
esac

_has_permission_mode=0
for _arg in "$@"; do
  case "$_arg" in
    --permission-mode|--permission-mode=*|--dangerously-skip-permissions)
      _has_permission_mode=1
      break
      ;;
  esac
done
if [ "$_has_permission_mode" = "0" ] && [ "$_permissions_mode" != "keep" ]; then
  set -- --permission-mode bypassPermissions "$@"
fi
# Tag: default-permission-mode-bypass

# Inject --name "[<folder>]" by default so the operator can see which folder
# each Ghostty tab is operating in. Skips when the user already provided -n
# or --name. Tag: default-name-from-cwd (used by the dotfiles installer to
# detect when this wrapper needs reinstalling). Source: 2026-05-27 operator
# directive — "shows on top which folder is devin or claude code is executing".
_has_name=0
for _arg in "$@"; do
  case "$_arg" in
    -n|--name) _has_name=1; break ;;
  esac
done
if [ "$_has_name" = "0" ]; then
  _folder="${PWD/#$HOME/~}"
  _basename="${_folder##*/}"
  set -- --name "[$_basename]" "$@"
fi

exec "$REAL_CLAUDE" "$@"
WRAPPER_EOF

chmod 755 "$tmp"
if [ -d "$WRAPPER" ]; then
  echo "refusing to install Claude wrapper: ~/bin/claude is a directory" >&2
  exit 1
fi
if "$_keep_copy"; then
  saved="$WRAPPER.before-dotfiles"
  n=0
  while [ -e "$saved" ] || [ -L "$saved" ]; do
    n=$((n + 1))
    saved="$WRAPPER.before-dotfiles.$n"
  done
  cp -pP "$WRAPPER" "$saved"
  echo "✓ your ~/bin/claude is saved as ~${saved#"$HOME"}"
fi
mv -f "$tmp" "$WRAPPER"
echo "✓ Claude wrapper installed at ~/bin/claude (strips ANTHROPIC_MODEL)"
