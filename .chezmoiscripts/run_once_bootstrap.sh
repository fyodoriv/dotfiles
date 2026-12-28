#!/bin/bash
# First-run setup: install Homebrew and Xcode CLT if missing.
# chezmoi runs this exactly once (tracked by script name hash).
set -euo pipefail

# ── Xcode Command Line Tools ────────────────────────────────────
if ! xcode-select -p &>/dev/null; then
  echo "→ Installing Xcode Command Line Tools..."
  xcode-select --install
  echo ""
  echo "Xcode CLT installer opened. After it completes, re-run: chezmoi apply"
  exit 1
fi
echo "✓ Xcode Command Line Tools"

# ── Homebrew ────────────────────────────────────────────────────
if ! command -v brew &>/dev/null; then
  echo "→ Installing Homebrew..."
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

  # Add brew to PATH for the rest of this script
  if [ -f /opt/homebrew/bin/brew ]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [ -f /usr/local/bin/brew ]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
fi
echo "✓ Homebrew $(brew --version | head -1)"

# ── Essential tools needed by other scripts ─────────────────────
if ! command -v chezmoi &>/dev/null; then
  brew install chezmoi
fi

# ── Git identity (gitconfig.local) ──────────────────────────────
# Resolve DOTFILES_DIR robustly — chezmoi may invoke this script from a
# tmpdir-staged copy where `dirname $0/..` would point to the tmpdir's
# parent, not the dotfiles checkout. The `||` fallback in the previous
# implementation never fired because `cd <tmpdir>/..` succeeds; the
# gitconfig.local.example copy then silently skipped. Same shape used by
# `run_after_agentbrew-sync.sh::_resolve_dotfiles_dir` — probe
# `dirname $0/..` first (works when run from the repo directly), fall
# back to `chezmoi source-path` (chezmoi is installed above this line),
# then check the two known checkout layouts. Marker file
# `gitconfig.local.example` confirms we landed in the right repo.
_resolve_dotfiles_dir() {
  local candidate
  candidate="$(cd "$(dirname "$0")/.." 2>/dev/null && pwd || true)"
  [ -n "$candidate" ] && [ -f "$candidate/gitconfig.local.example" ] && { printf '%s' "$candidate"; return 0; }

  if command -v chezmoi &>/dev/null; then
    candidate="$(chezmoi source-path 2>/dev/null || true)"
    [ -n "$candidate" ] && [ -f "$candidate/gitconfig.local.example" ] && { printf '%s' "$candidate"; return 0; }
  fi

  for candidate in \
    "${DOTFILES_REPOS_DIR:-$HOME/apps}/dotfiles" \
    "${DOTFILES_REPOS_DIR:-$HOME/apps}/tooling/dotfiles"
  do
    [ -f "$candidate/gitconfig.local.example" ] && { printf '%s' "$candidate"; return 0; }
  done
  return 1
}
DOTFILES_DIR="$(_resolve_dotfiles_dir || true)"
if [ -z "$DOTFILES_DIR" ]; then
  echo "○ Could not resolve dotfiles repo path — skipping gitconfig.local setup. Run \`dotfiles apply\` after the checkout lands at \$DOTFILES_REPOS_DIR/{dotfiles,tooling/dotfiles}." >&2
  # Continue rather than exit — Homebrew + Xcode CLT setup above is more
  # critical than gitconfig.local. The next `dotfiles apply` will retry.
  DOTFILES_DIR=""
fi
GITCONFIG_LOCAL="$HOME/.gitconfig.local"
GITCONFIG_EXAMPLE="$DOTFILES_DIR/gitconfig.local.example"
# The example's name and email are no identity (#1676), so a file that still
# holds one of them gets the question again.
_name_unset='^\([[:space:]]*name = \)Your Name[[:space:]]*$'
_email_unset='^\([[:space:]]*email = \)your@email\.com[[:space:]]*$'
identity_source=""
if [ ! -f "$GITCONFIG_LOCAL" ]; then
  [ ! -f "$GITCONFIG_EXAMPLE" ] || identity_source="$GITCONFIG_EXAMPLE"
elif grep -q -e "$_name_unset" -e "$_email_unset" "$GITCONFIG_LOCAL"; then
  identity_source="$GITCONFIG_LOCAL"
fi
if [ -n "$identity_source" ]; then
  echo ""
  echo "→ Setting up git identity (~/.gitconfig.local)..."
  # bin/dotfiles-install passes the answers it already collected; without a
  # terminal there is nobody to ask, so leave the placeholders for later.
  git_name="${DOTFILES_GIT_NAME:-}"
  git_email="${DOTFILES_GIT_EMAIL:-}"
  # Ask first and write afterwards: a stop at a question changes no file.
  if [ -t 0 ]; then
    while [ -z "$git_name" ] && grep -q "$_name_unset" "$identity_source"; do
      printf "  Your name (required): "
      read -r git_name
    done
    while [ -z "$git_email" ] && grep -q "$_email_unset" "$identity_source"; do
      printf "  Your email (required): "
      read -r git_email
    done
  elif [ -z "$git_name" ] || [ -z "$git_email" ]; then
    echo "  ○ No terminal: edit ~/.gitconfig.local to set your git name and email."
  fi
  # Read the file again: it can have changed while a question was open. Only
  # the unset name and email change in the file as it is now.
  [ ! -f "$GITCONFIG_LOCAL" ] || identity_source="$GITCONFIG_LOCAL"
  # Escape special characters for sed replacement (handles / \ & |)
  _sed_escape() { printf '%s' "$1" | sed 's/[\\&|]/\\&/g'; }
  # A linked file stays a link: write to what it points at.
  # The step limit stops at links that point in a circle.
  target="$GITCONFIG_LOCAL"
  steps=0
  while [ -L "$target" ]; do
    steps=$((steps + 1))
    if [ "$steps" -gt 40 ]; then
      echo "⚠ ~/.gitconfig.local links in a circle, so it was not written. Fix the link, then set your git name and email in it." >&2
      echo "✓ Bootstrap complete"
      exit 0
    fi
    link="$(readlink "$target")"
    case "$link" in /*) target="$link" ;; *) target="$(dirname "$target")/$link" ;; esac
  done
  # Build the whole file beside the target, then move it into place.
  tmp="$(mktemp "$target.XXXXXX")"
  cp -p "$identity_source" "$tmp"
  if [ -n "$git_name" ]; then
    sed -i.bak "s|$_name_unset|\1$(_sed_escape "$git_name")|" "$tmp" && rm -f "$tmp.bak"
  fi
  if [ -n "$git_email" ]; then
    sed -i.bak "s|$_email_unset|\1$(_sed_escape "$git_email")|" "$tmp" && rm -f "$tmp.bak"
  fi
  # A file made while a question was open can lack the name or email line.
  [ -z "$git_name" ] || git config -f "$tmp" user.name >/dev/null || git config -f "$tmp" user.name "$git_name"
  [ -z "$git_email" ] || git config -f "$tmp" user.email >/dev/null || git config -f "$tmp" user.email "$git_email"
  mv "$tmp" "$target"
  echo "✓ Wrote ~/.gitconfig.local"
fi

echo "✓ Bootstrap complete"
