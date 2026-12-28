# shellcheck shell=bash
# Hold a formula while the weekly upstream check reports it broken (#958).
#
# The check (.github/workflows/brew-audit.yml) keeps one open bot issue with a
# "Failed formula: <name> <version>" line for each failure. upstream_holds_sync
# pins those formulas and unpins them when the issue closes, or when a newer
# report no longer names them because their check passed. It unpins only what it pinned: ~/.local/state/dotfiles/upstream-holds lists them.
# No network or an unreadable answer changes nothing. It never fails the caller.

# _upstream_holds_save <file> <names>: replace the record in one step.
_upstream_holds_save() {
  mkdir -p "${1%/*}" 2>/dev/null && printf '%s\n' "$2" > "$1.tmp" && mv "$1.tmp" "$1"
}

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
  # Only the bot and the repo owner can edit the bot's issue, so trust its lines.
  # The repo is public: anyone can open an issue with this title, so the author
  # must be the bot, and only the checked formulas are read.
  failed="$(printf '%s' "$answer" | jq -r '
    def report: .title == "Weekly upstream compatibility failure"
      and .user.login == "github-actions[bot]" and .pull_request == null;
    if type != "array" then error("not an issue list")
    # One page only: a full page without the report may have cut it off.
    elif length >= 100 and (any(.[]; report) | not) then error("cut off")
    else .[] end
    | select(report)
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

  # Accepted loss: a hand pin that replaces an automatic one is freed with it.
  while read -r formula version; do
    [ -n "$formula" ] || continue
    # A pin that is already there stays as it is, whoever made it.
    grep -qx "$formula" <<< "$pinned" && continue
    # Not a Homebrew formula on this Mac: nothing to hold.
    brew list --versions "$formula" >/dev/null 2>&1 || continue
    # Record first: a stop after the pin must leave a pin that gets released.
    grep -qx "$formula" <<< "$held" || held="$held${held:+$'\n'}$formula"
    if ! _upstream_holds_save "$state" "$held"; then
      echo "○ Not holding $formula: cannot write $state."
      held="$(grep -vx "$formula" <<< "$held" || true)"
      continue
    fi
    if ! brew pin "$formula" >/dev/null 2>&1; then
      held="$(grep -vx "$formula" <<< "$held" || true)"
      continue
    fi
    echo "○ Held $formula: the weekly upstream check failed (version $version). It is freed when that issue closes."
  done <<< "$failed"

  _upstream_holds_save "$state" "$held" || true
  return 0
}
