# shellcheck shell=bash
# Hold a formula while the weekly upstream check reports it broken (#958).
#
# The check (.github/workflows/brew-audit.yml) keeps one open bot issue with a
# "Failed formula: <name> <version>" line for each failure. upstream_holds_sync
# pins those formulas and unpins them when the issue no longer names them. It
# unpins only what it pinned: ~/.local/state/dotfiles/upstream-holds lists them.
# No network or an unreadable answer changes nothing. It never fails the caller.

upstream_holds_sync() {
  [ "${DOTFILES_UPSTREAM_HOLDS:-1}" = 1 ] || return 0
  local tool
  for tool in brew curl jq; do
    command -v "$tool" >/dev/null 2>&1 || return 0
  done

  local repo="${DOTFILES_UPSTREAM_REPO:-fyodoriv/dotfiles}"
  local state="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles/upstream-holds"
  local answer failed pinned held="" formula version

  answer="$(curl -fsS --max-time 20 \
    "https://api.github.com/repos/$repo/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100" \
    2>/dev/null)" || return 0
  [ -n "$answer" ] || return 0
  # The repo is public: anyone can open an issue with this title, so the author
  # must be the bot, and only the checked formulas are read.
  failed="$(printf '%s' "$answer" | jq -r '
    if type != "array" then error("not an issue list") else .[] end
    | select(.title == "Weekly upstream compatibility failure"
        and .user.login == "github-actions[bot]" and .pull_request == null)
    | (.body // "") | split("\n")[]
    | capture("^Failed formula: (?<name>chezmoi|topgrade|mise) (?<version>[0-9A-Za-z._+-]+)")
    | "\(.name) \(.version)"' 2>/dev/null)" || return 0
  pinned="$(brew list --pinned 2>/dev/null)" || return 0

  [ ! -f "$state" ] || held="$(cat "$state")"

  for formula in $held; do
    grep -q "^$formula " <<< "$failed" && continue
    if ! grep -qx "$formula" <<< "$pinned" || brew unpin "$formula" >/dev/null 2>&1; then
      held="$(grep -vx "$formula" <<< "$held" || true)"
      echo "○ Freed $formula: the weekly upstream check no longer reports it."
    fi
  done

  while read -r formula version; do
    [ -n "$formula" ] || continue
    # A pin that is already there stays as it is, whoever made it.
    grep -qx "$formula" <<< "$pinned" && continue
    # Not a Homebrew formula on this Mac: nothing to hold.
    brew list --versions "$formula" >/dev/null 2>&1 || continue
    brew pin "$formula" >/dev/null 2>&1 || continue
    grep -qx "$formula" <<< "$held" || held="$held${held:+$'\n'}$formula"
    echo "○ Held $formula: the weekly upstream check failed on $version. It is freed when that issue closes."
  done <<< "$failed"

  mkdir -p "${state%/*}" && printf '%s\n' "$held" > "$state"
  return 0
}
