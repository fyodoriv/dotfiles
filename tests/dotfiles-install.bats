#!/usr/bin/env bats
# bin/dotfiles-install: plan, backup, apply, heal, verify, auto-restore, and
# the agentbrew hand-off. chezmoi, defaults, launchctl, brew, zsh, and the
# doctor are stubs, so nothing touches the real Mac.

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  export HOME="$TEST_DIR/home" XDG_STATE_HOME="$TEST_DIR/home/.local/state"
  STUBS="$TEST_DIR/stubs"; LOG="$TEST_DIR/calls.log"; STORE="$TEST_DIR/defaults"
  unset XDG_CONFIG_HOME
  mkdir -p "$HOME/.config/chezmoi" "$STUBS" "$STORE"
  printf '# my zshrc\n' > "$HOME/.zshrc"
  printf 'old-config\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  printf 'original-dock\n' > "$STORE/com.apple.dock"

  stub() { printf '#!/bin/bash\n%s\n' "$2" > "$STUBS/$1"; chmod +x "$STUBS/$1"; }
  stub chezmoi 'echo "chezmoi $*" >> "$LOG"
cfg="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi"
if [ -n "${REAL_CHEZMOI:-}" ]; then
  case "$1" in init|execute-template) exec "$REAL_CHEZMOI" "$@" ;; esac
fi
case "$1" in
  execute-template)
    case "$*" in
      *git_maintenance*) echo "false false false core true" ;;
      *) echo core ;;
    esac ;;
  init)
    [ -z "${FAIL_INIT:-}" ] || exit 1
    echo "answers: $DOTFILES_INSTALL_PROFILE $DOTFILES_INSTALL_NAME $DOTFILES_INSTALL_EMAIL" >> "$LOG"
    # Models .chezmoi.yaml.tmpl: the installer env wins, then the saved choice, then off.
    prefs="${DOTFILES_MACOS_PREFERENCES:-}"
    [ -n "$prefs" ] || { grep -q "macos_preferences: true" "$cfg/chezmoi.yaml" 2>/dev/null && prefs=true || prefs=false; }
    mkdir -p "$cfg"; printf "data: {}\nmacos_preferences: %s\n" "$prefs" > "$cfg/chezmoi.yaml" ;;
  managed)
    [ -z "${STOP_AT_MANAGED:-}" ] || { kill -TERM "$PPID"; exit 0; }
    case "$*" in
      *dirs*) printf ".agent-browser\n"; [ -z "${FRESH_TARGETS:-}" ] || echo .config/ghostty
         [ -z "${SSH_TARGETS:-}" ] || printf ".config\n.ssh\n" ;;
      *) printf ".zshrc\n.gitconfig\n.agent-browser/config.json\n"
         [ -z "${FRESH_TARGETS:-}" ] || printf ".vimrc\n.config/ghostty/config\n"
         [ -z "${SSH_TARGETS:-}" ] || echo .ssh/config ;;
    esac ;;
  apply)
    if [ -n "${CONFIG_HELPER:-}" ]; then
      for tool in vim tmux ideavim ghostty; do
        bash "$CONFIG_HELPER" prepare auto "$tool" || exit 1
      done
    fi
    echo "# dotfiles zshrc" > "$HOME/.zshrc"; echo "[user]" > "$HOME/.gitconfig"
    mkdir -p "$HOME/.agent-browser"; echo "{}" > "$HOME/.agent-browser/config.json"
    [ -z "${SSH_TARGETS:-}" ] || { mkdir -p "$HOME/.ssh"; echo "Host *" > "$HOME/.ssh/config"; }
    [ -z "${SCRIPT_CACHE:-}" ] || { mkdir -p "$HOME/.cache/e2e-tool"; echo x > "$HOME/.cache/e2e-tool/data"; }
    mkdir -p "$HOME/Library/LaunchAgents"; echo plist > "$HOME/Library/LaunchAgents/com.dotfiles.sync.plist"
    if grep -q "macos_preferences: true" "$cfg/chezmoi.yaml" && [ "${DOTFILES_SKIP_MACOS_DEFAULTS:-}" != 1 ]; then
      defaults write com.apple.dock autohide -bool true; defaults write com.apple.finder X -bool true
      defaults write com.apple.Spotlight orderedItems -array item
      defaults -currentHost write com.apple.controlcenter AirplayReceiver -int 0
    fi
    exit "${FAIL_APPLY:-0}" ;;
  verify)
    # Real chezmoi verify always fails while scripts are included.
    [[ " $* " == *" --exclude scripts "* ]] || exit 1
    exit "${FAIL_VERIFY:-0}" ;;
esac'
  stub defaults 'echo "defaults $*" >> "$LOG"
if [ "$1" = -currentHost ]; then
  case "$2" in
    read) [ -e "$STORE/host" ] && cat "$STORE/host" || { echo "does not exist" >&2; exit 1; } ;;
    read-type) echo "Type is integer" ;;
    write) echo "$6" > "$STORE/host" ;;
    delete) rm -f "$STORE/host" ;;
  esac
  exit 0
fi
case "$1" in
  export)
    [ "${FAIL_EXPORT:-}" != "$2" ] || exit 1
    [ "$3" = - ] || exec > "$3"
    echo "<plist version=\"1.0\"><dict>"
    if [ -f "$STORE/$2" ]; then
      while IFS= read -r key; do echo "<key>$key</key><true/>"; done < "$STORE/$2"
    fi
    echo "</dict></plist>"
    ;;
  import)
    # Like macOS, merge into the live domain. Preserve keys missing from the snapshot.
    sed -n "s|<key>\(.*\)</key><true/>|\1|p" "$3" >> "$STORE/$2" ;;
  write) echo "changed-$3" >> "$STORE/$2" ;;
  delete) [ "${IGNORE_DELETE:-}" = "$2" ] || rm -f "$STORE/$2" ;;
esac'
  for tool in launchctl brew killall xcode-select; do stub "$tool" "echo \"$tool \$*\" >> \"\$LOG\""; done
  stub zsh 'exit 0'
  # Real installs never start twice in one second, and the install refuses to
  # share a backup folder. So each backup stamp here waits for a new second.
  stub date 'if [ "$*" = "+%Y%m%d-%H%M%S" ]; then
  last="${0%/*}/last-stamp"; now="$(/bin/date "$@")"
  while [ "$now" = "$(cat "$last" 2>/dev/null)" ]; do sleep 0.1; now="$(/bin/date "$@")"; done
  echo "$now" | tee "$last"; exit 0
fi
exec /bin/date "$@"'
  stub doctor 'echo "doctor $*" >> "$LOG"'
  # Homebrew jq lives under the brew prefix; the endpoint scripts need it.
  mkdir -p "$TEST_DIR/brew/bin"; printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/brew/bin/jq"; chmod +x "$TEST_DIR/brew/bin/jq"
  export PATH="$STUBS:$PATH" LOG STORE DOTFILES_INSTALL_DOCTOR="$STUBS/doctor" DOTFILES_BREW_PREFIX="$TEST_DIR/brew"
}

teardown() { rm -rf "$TEST_DIR"; }

@test "plan explains needs, steps, backup, rollback limits, and choices, and changes nothing" {
  run bash "$REPO/bin/dotfiles-install" plan
  [ "$status" -eq 0 ]
  for text in "~/.ssh/config" "~/.gradle/gradle.properties" "~/.gitconfig" "What you need" "Your Mac password" "Back up to" "macOS settings domains" \
    "restores the backup automatically" "Homebrew packages stay installed" "Also install agentbrew" \
    "Slack, Outlook, Ghostty, and WebStorm" "Permissions it may ask for" "--with-preferences" "dotfiles-defaults-preview --changed"; do
    [[ "$output" == *"$text"* ]] || { echo "missing: $text"; return 1; }
  done
  [ ! -e "$XDG_STATE_HOME/dotfiles" ]
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
}

@test "plan says will be installed for missing chezmoi and Homebrew jq, and installs nothing" {
  rm -f "$STUBS/chezmoi" "$TEST_DIR/brew/bin/jq"
  run env PATH="$STUBS:/usr/bin:/bin" /bin/bash "$REPO/bin/dotfiles-install" plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"chezmoi: will be installed"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"jq (Homebrew): will be installed"* ]] || { echo "$output"; return 1; }
  if printf '%s\n' "$output" | grep -E '✓ (chezmoi|jq)'; then return 1; fi
  if grep -q 'brew install' "$LOG" 2>/dev/null; then cat "$LOG"; return 1; fi
}

@test "preflight finds Homebrew outside PATH for plan and run" {
  stub brew 'echo "brew $*" >> "$LOG"
if [ "$1" = install ]; then
  cp "$DOTFILES_BREW_PREFIX/bin/jq" "$DOTFILES_BREW_PREFIX/bin/$2"
fi'
  mv "$STUBS/brew" "$DOTFILES_BREW_PREFIX/bin/brew"
  local args=(env PATH="$STUBS:/usr/bin:/bin" DOTFILES_INSTALL_TOOLS="jq missing-tool" /bin/bash "$REPO/bin/dotfiles-install")
  run "${args[@]}" plan
  [[ "$output" == *"✓ Homebrew"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"$DOTFILES_BREW_PREFIX/bin/brew shellenv"* ]]
  [[ "$output" == *"missing-tool: will be installed"* ]]
  [ ! -e "$DOTFILES_BREW_PREFIX/bin/missing-tool" ]

  run "${args[@]}" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'brew install missing-tool' "$LOG"
  [[ "$output" == *"✓ missing-tool (installed)"* ]]
}

@test "preflight stops when Homebrew is absent from PATH and the selected prefix" {
  rm "$STUBS/brew"
  run env PATH="$STUBS:/usr/bin:/bin" /bin/bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ Homebrew: install it from https://brew.sh"* ]]
}

@test "run installs Homebrew jq when only /usr/bin/jq is on PATH" {
  cp "$STUBS/brew" "$DOTFILES_BREW_PREFIX/bin/brew"
  rm -f "$TEST_DIR/brew/bin/jq"
  stub brew "echo \"brew \$*\" >> \"\$LOG\"; [ \"\$1 \$2\" = 'install jq' ] && printf '#!/bin/bash\\nexit 0\\n' > \"$TEST_DIR/brew/bin/jq\" && chmod +x \"$TEST_DIR/brew/bin/jq\"; exit 0"
  run env PATH="$STUBS:/usr/bin:/bin" /bin/bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'brew install jq' "$LOG"
  [[ "$output" == *"jq (Homebrew) (installed)"* ]]
}

@test "a failed apply removes the targets it created, so the file list matches the one before" {
  mkdir -p "$HOME/Library/LaunchAgents"
  # Everything but the backup itself (under ~/.local/state) must match.
  list() { (cd "$HOME" && find . | grep -vxE '\./\.local(/state.*)?' | LC_ALL=C sort); }
  local before; before="$(list)"
  FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.agent-browser" ] || { echo "left behind: $(cd "$HOME" && find .agent-browser)"; return 1; }
  diff <(printf '%s\n' "$before") <(list)
}

@test "restore keeps the keys and settings made after the install in folders it created (#1676)" {
  # A new Mac: no ~/.ssh and no ~/.config before the install.
  rm -rf "$HOME/.config"
  export SSH_TARGETS=1
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  mkdir -p "$HOME/.config/other"
  echo key > "$HOME/.ssh/id_ed25519"
  echo mine > "$HOME/.config/other/settings"
  # chezmoi's own state file, which the real apply writes here.
  echo state > "$HOME/.config/chezmoi/chezmoistate.boltdb"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.ssh/id_ed25519")" = key ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.config/other/settings")" = mine ]
  # Managed files go, and so does each new folder that is then empty.
  [ ! -e "$HOME/.ssh/config" ]
  [ ! -e "$HOME/.config/chezmoi" ]
  [ ! -e "$HOME/.agent-browser" ]
  [[ "$output" == *"Look inside before you delete"* ]] || { echo "$output"; return 1; }
}

@test "restore leaves a new folder that is now a link, and the files behind it (#1676)" {
  export SSH_TARGETS=1
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  # The person moves the new folder and links it back.
  mv "$HOME/.ssh" "$HOME/my-ssh"
  ln -s "$HOME/my-ssh" "$HOME/.ssh"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -L "$HOME/.ssh" ] || { echo "$output"; return 1; }
  [ -f "$HOME/my-ssh/config" ] || { echo "$output"; return 1; }
}

@test "restore keeps a personal file behind a folder that became a link after the install (#1762)" {
  export FRESH_TARGETS=1
  mkdir -p "$HOME/.config/ghostty"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  rm -rf "$HOME/.config/ghostty"
  mkdir "$HOME/my-ghostty"
  echo mine > "$HOME/my-ghostty/config"
  ln -s "$HOME/my-ghostty" "$HOME/.config/ghostty"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/my-ghostty/config")" = mine ] || { echo "$output"; return 1; }
  [[ "$output" == *"Kept ~/.config/ghostty/config because its parent folder changed"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"✓ Restored files"* ]] || { echo "$output"; return 1; }
  # The path did not exist at install, so the archive has no copy to name.
  [[ "$output" != *"The backed-up files are in"* ]] || { echo "$output"; return 1; }
}

@test "restore does not overwrite a backed-up path behind a folder that changed to a link (#1762)" {
  mkdir "$HOME/.agent-browser"
  echo before > "$HOME/.agent-browser/config.json"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  mv "$HOME/.agent-browser" "$HOME/my-browser"
  echo mine > "$HOME/my-browser/config.json"
  ln -s "$HOME/my-browser" "$HOME/.agent-browser"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/my-browser/config.json")" = mine ] || { echo "$output"; return 1; }
  # The rest of the backup still comes back.
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ] || { echo "$output"; return 1; }
  [[ "$output" == *"The backed-up files are in"* ]] || { echo "$output"; return 1; }
}

@test "restore of a backup without links.txt keeps every path behind a folder link (#1762)" {
  mkdir "$HOME/.agent-browser"
  echo before > "$HOME/.agent-browser/config.json"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  rm "$XDG_STATE_HOME"/dotfiles/install-backups/*/links.txt
  mv "$HOME/.agent-browser" "$HOME/my-browser"
  echo mine > "$HOME/my-browser/config.json"
  ln -s "$HOME/my-browser" "$HOME/.agent-browser"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/my-browser/config.json")" = mine ] || { echo "$output"; return 1; }
  [[ "$output" == *"Kept ~/.agent-browser/config.json: ~/.agent-browser is a link"* ]] || { echo "$output"; return 1; }
  # An older backup cannot say that the link is new (#1766).
  [[ "$output" == *"path(s) behind a folder link"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"✓ Restored files"* ]] || { echo "$output"; return 1; }
}

@test "restore does not remove or start a kept LaunchAgent (#1762)" {
  local agent=com.dotfiles.dotfiles-sync.plist
  mkdir -p "$HOME/Library/LaunchAgents"
  echo before > "$HOME/Library/LaunchAgents/$agent"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  mv "$HOME/Library/LaunchAgents" "$HOME/my-agents"
  echo mine > "$HOME/my-agents/$agent"
  ln -s "$HOME/my-agents" "$HOME/Library/LaunchAgents"
  # Sync is off in this setup. The second pass is a backup without links.txt.
  for pass in links no-links; do
    [ "$pass" = links ] || rm "$XDG_STATE_HOME"/dotfiles/install-backups/*/links.txt
    : > "$LOG"
    run bash "$REPO/bin/dotfiles-install" restore --yes
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [ "$(cat "$HOME/my-agents/$agent")" = mine ] || { echo "$output"; return 1; }
    [[ "$output" == *"Kept ~/Library/LaunchAgents/$agent"* ]] || { echo "$output"; return 1; }
    if grep -q "launchctl bootstrap.*$agent" "$LOG"; then cat "$LOG"; return 1; fi
  done
}

@test "restore keeps a chezmoi config outside HOME behind a new folder link (#1762)" {
  export XDG_CONFIG_HOME="$TEST_DIR/xdg"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  echo xdg-config > "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  mv "$XDG_CONFIG_HOME/chezmoi" "$TEST_DIR/my-chezmoi"
  echo mine > "$TEST_DIR/my-chezmoi/chezmoi.yaml"
  ln -s "$TEST_DIR/my-chezmoi" "$XDG_CONFIG_HOME/chezmoi"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$TEST_DIR/my-chezmoi/chezmoi.yaml")" = mine ] || { echo "$output"; return 1; }
  [[ "$output" == *"Kept $XDG_CONFIG_HOME/chezmoi/chezmoi.yaml because its parent folder changed"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"The backed-up config is in "* ]] || { echo "$output"; return 1; }
}

@test "restore writes through a folder that was already a link at install (#1762)" {
  mkdir "$HOME/linked-browser"
  echo before > "$HOME/linked-browser/config.json"
  ln -s "$HOME/linked-browser" "$HOME/.agent-browser"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -L "$HOME/.agent-browser" ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/linked-browser/config.json")" = before ] || { echo "$output"; return 1; }
  [[ "$output" == *"✓ Restored files"* ]] || { echo "$output"; return 1; }
}

@test "a failed run removes a chezmoi config folder it created and lists script leftovers it keeps" {
  rm -rf "$HOME/.config"
  SCRIPT_CACHE=1 FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [ ! -e "$HOME/.config" ] || { echo "left behind: $(cd "$HOME" && find .config)"; return 1; }
  [[ "$output" == *"not chezmoi targets, so restore keeps them"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"      ~/.cache"* ]]
  [[ "$output" != *"~/.cache/e2e-tool"* ]]
  # Paths were kept, so it must not claim the Mac is exactly as before.
  [[ "$output" != *"Your Mac is back to how it was before"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"apart from the new path(s) listed above"* ]] || { echo "$output"; return 1; }
  [ -e "$HOME/.cache/e2e-tool/data" ]
}

@test "plan shows this Mac's baseline: zsh start median, free disk, and the profile's disk use" {
  stub zsh 'echo "zsh $*" >> "$LOG"; exit 0'
  run bash "$REPO/bin/dotfiles-install" plan
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" =~ zsh\ start:\ median\ [0-9]+\ ms\ of\ 3\ runs ]] || { echo "$output"; return 1; }
  [[ "$output" =~ Free\ disk:\ [0-9]+\.[0-9]\ GB ]] || { echo "$output"; return 1; }
  [[ "$output" =~ Expected\ disk\ use\ \(core\):\ about\ [0-9.]+\ GB ]] || { echo "$output"; return 1; }
  [[ "$output" == *"dotfiles metrics --baseline"* ]]
  [ "$(grep -c '^zsh -i -c exit' "$LOG")" -eq 3 ]
  run bash "$REPO/bin/dotfiles-install" plan --profile full
  [[ "$output" =~ Expected\ disk\ use\ \(full\):\ about\ [0-9.]+\ GB ]] || { echo "$output"; return 1; }
}

@test "run saves an install receipt: the before snapshot, its time, and the outcome" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  receipt="$XDG_STATE_HOME/dotfiles/install-receipt.json"
  [ -f "$receipt" ] || { echo "no receipt at $receipt"; return 1; }
  jq -e '.profile == "core"' "$receipt"
  jq -e '(.before.zsh_ms | type) == "number" and (.before.free_gb | type) == "number"' "$receipt"
  # The snapshot is taken before apply adds com.dotfiles.sync.plist.
  jq -e '.before.launchagents == 0' "$receipt"
  jq -e '.run.ok == true and (.run.seconds | type) == "number" and .run.seconds >= 0' "$receipt"
  jq -e '(.before.taken_at | type) == "string" and (.run.finished_at | type) == "string"' "$receipt"
}

@test "the before snapshot also records the agent setup that was there" {
  mkdir -p "$HOME/.claude/skills/a" "$HOME/.claude/skills/b"
  printf '%s\n' '{"permissions":{"defaultMode":"default"},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"x"}]}]}}' > "$HOME/.claude/settings.json"
  printf 'hello\n' > "$HOME/.claude/CLAUDE.md"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  receipt="$XDG_STATE_HOME/dotfiles/install-receipt.json"
  jq -e '.before.claude_skills == 2 and .before.claude_hooks == 1' "$receipt"
  jq -e '.before.claude_md_bytes == 6 and .before.claude_permissions == "default"' "$receipt"
}

@test "with no Claude setup the agent fields are zero and none" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  jq -e '.before.claude_skills == 0 and .before.claude_hooks == 0 and .before.claude_md_bytes == 0 and .before.claude_permissions == "none"' \
    "$XDG_STATE_HOME/dotfiles/install-receipt.json"
}

@test "a failed run records the failure in the receipt" {
  FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  jq -e '.run.ok == false and .run.failed_step == "chezmoi apply"' "$XDG_STATE_HOME/dotfiles/install-receipt.json"
}

@test "a second run keeps the first before snapshot" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  first="$(jq -r '.before.taken_at' "$XDG_STATE_HOME/dotfiles/install-receipt.json")"
  sleep 1
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ]
  jq -e --arg t "$first" '.before.taken_at == $t and .before.launchagents == 0' "$XDG_STATE_HOME/dotfiles/install-receipt.json"
}

@test "metrics --gains shows before vs now, time to configured, and labels estimates" {
  mkdir -p "$XDG_STATE_HOME/dotfiles"
  printf '%s\n' '{"profile":"core","before":{"taken_at":"2026-10-01T10:00:00Z","zsh_ms":400,"free_gb":200.5,"launchagents":3,"claude_skills":5,"claude_hooks":0,"claude_md_bytes":0,"claude_permissions":"default"},"run":{"started_at":"2026-10-01T10:00:00Z","finished_at":"2026-10-01T10:14:00Z","seconds":840,"ok":true}}' \
    > "$XDG_STATE_HOME/dotfiles/install-receipt.json"
  printf '%s\n' '{"task":"sync","timestamp":"2026-10-05T10:00:00Z","seconds_saved":120,"units":1}' \
    '{"task":"sync","timestamp":"2026-09-01T10:00:00Z","seconds_saved":999,"units":1}' > "$HOME/.dotfiles-stats.jsonl"
  run bash "$REPO/bin/dotfiles-metrics" --gains
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"zsh start"*"400"* ]] || { echo "$output"; return 1; }
  # The default-Mac number: the same Mac with an empty zsh config.
  [[ "$output" =~ empty\ zsh\ config[^$'\n']*:\ [0-9]+\ ms($'\n'|$) ]] || { echo "$output"; return 1; }
  [[ "$output" == *"LaunchAgents"*"3"* ]]
  [[ "$output" == *"Claude skills"*"5"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Claude permissions"*"default"* ]]
  [[ "$output" == *"Time to configured: 14 min"* ]]
  # Only stats rows after the install count, and they are called estimates.
  [[ "$output" == *"2 min"*"estimate"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"999"* ]]
}

@test "metrics --gains without a receipt says how to get one, and still prints stock and now" {
  command -v zsh >/dev/null 2>&1 || skip "no zsh"
  run bash "$REPO/bin/dotfiles-metrics" --gains
  [ "$status" -eq 0 ]
  [[ "$output" == *"No install receipt yet"*"dotfiles-install run"* ]]
  [[ "$output" =~ zsh\ start\ now:\ +[0-9]+\ ms($'\n'|$) ]] || { echo "$output"; return 1; }
  [[ "$output" =~ empty\ zsh\ config[^$'\n']*:\ +[0-9]+\ ms($'\n'|$) ]] || { echo "$output"; return 1; }
  [[ "$output" != *"Before"* ]]
}

@test "run refuses without --yes" {
  run bash "$REPO/bin/dotfiles-install" run
  [ "$status" -eq 2 ]
}

@test "run backs up, applies with the answers, heals, verifies, and suggests a fork PR" {
  run bash "$REPO/bin/dotfiles-install" run --yes --profile full --name "Alex Example" --email alex@example.com --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -Fxq 'answers: full Alex Example alex@example.com' "$LOG"
  grep -q 'chezmoi apply' "$LOG"
  grep -q 'doctor --fix' "$LOG"
  grep -q 'chezmoi verify' "$LOG"
  [[ "$output" == *"dotfiles contribute"* ]]
  [[ "$output" == *"add a test and update the docs"* ]]
  local backup; backup="$(ls "$XDG_STATE_HOME/dotfiles/install-backups")"
  [ -f "$XDG_STATE_HOME/dotfiles/install-backups/$backup/defaults/com.apple.dock.plist" ]
  [ "$(cat "$XDG_STATE_HOME/dotfiles/install-backups/$backup/chezmoi.yaml")" = "old-config" ]
}

@test "install backs up and restores the chezmoi config below XDG_CONFIG_HOME (#1762)" {
  export XDG_CONFIG_HOME="$HOME/My Settings"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  echo xdg-config > "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" != *"New Mac"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"Existing chezmoi config at $XDG_CONFIG_HOME/chezmoi/chezmoi.yaml backed up."* ]] || { echo "$output"; return 1; }
  [ "$(cat "$XDG_STATE_HOME"/dotfiles/install-backups/*/chezmoi.yaml)" = xdg-config ]
  # The restore uses the recorded place, also from a shell without the variable.
  unset XDG_CONFIG_HOME
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/My Settings/chezmoi/chezmoi.yaml")" = xdg-config ]
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = old-config ]
}

@test "empty installer answers fail before changing saved settings" {
  for flag in --name --email --profile; do
    run bash "$REPO/bin/dotfiles-install" run --yes "$flag" ""
    [ "$status" -eq 2 ]
    [[ "$output" == *"$flag"* ]]
  done
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = "old-config" ]
}

@test "reruns update explicit answers and keep omitted answers and the receipt in sync" {
  export XDG_CONFIG_HOME="$HOME/.config"
  # Use real config rendering, but keep apply and all machine changes stubbed.
  REAL_CHEZMOI="$(PATH="${PATH#*:}" command -v chezmoi)"
  export REAL_CHEZMOI
  rm "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  local receipt="$XDG_STATE_HOME/dotfiles/install-receipt.json"
  local installer=(bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry)

  "${installer[@]}" --profile core --name Alice --email alice@example.com
  "$REAL_CHEZMOI" data --source "$REPO" | jq -e '.profile == "core" and .git_work_name == "Alice" and .git_work_email == "alice@example.com"'

  git config -f "$HOME/.gitconfig.local" user.name Alice
  git config -f "$HOME/.gitconfig.local" user.email alice@example.com
  run "${installer[@]}" --profile full --name "Bob Example" --email bob@example.com
  [ "$status" -eq 0 ]
  [[ "$output" == *"Keeping the existing Git identity"* ]]
  [ "$(git config -f "$HOME/.gitconfig.local" user.name)" = Alice ]
  [ "$(git config -f "$HOME/.gitconfig.local" user.email)" = alice@example.com ]
  "$REAL_CHEZMOI" data --source "$REPO" | jq -e '.profile == "full" and .git_work_name == "Bob Example" and .git_work_email == "bob@example.com"'
  jq -e '.profile == "full"' "$receipt"

  "${installer[@]}"
  "$REAL_CHEZMOI" data --source "$REPO" | jq -e '.profile == "full" and .git_work_name == "Bob Example" and .git_work_email == "bob@example.com"'
  jq -e '.profile == "full"' "$receipt"
}

@test "a failed verify restores files, LaunchAgents, chezmoi config, and macOS settings by itself" {
  FAIL_VERIFY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --with-preferences
  [ "$status" -eq 1 ]
  [[ "$output" == *"Critical error during verification"* ]]
  [[ "$output" == *"Your Mac is back to how it was before"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
  [ ! -e "$HOME/.gitconfig" ]
  [ ! -e "$HOME/Library/LaunchAgents/com.dotfiles.sync.plist" ]
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = "old-config" ]
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
  [ ! -e "$STORE/com.apple.finder" ]
  [ ! -e "$STORE/host" ]
}

install_configs() {
  export CONFIG_HELPER="$REPO/lib/vim-config.sh" XDG_CONFIG_HOME="$HOME/.config"
  configs=(.vimrc .tmux.conf .ideavimrc .config/ghostty/config)
  local rel
  if [ "$1" = own ]; then
    mkdir -p "$HOME/.config/ghostty"
    for rel in "${configs[@]}"; do
      case "$rel" in
        .vimrc|.ideavimrc) printf '" personal %s\n\n' "$rel" ;;
        *) printf '# personal %s\n\n' "$rel" ;;
      esac > "$HOME/$rel"
      cp "$HOME/$rel" "$TEST_DIR/${rel##*/}.original"
    done
  fi
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --profile full "${@:2}"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  for rel in "${configs[@]}"; do
    if [ "$rel" = .config/ghostty/config ]; then
      cmp "$REPO/dot_config/ghostty/config" "$HOME/$rel"
    else
      [ -L "$HOME/$rel" ]
    fi
  done
}

@test "one failed config reports the tool and lets the rest of restore finish (#1502)" {
  local plist="$HOME/Library/LaunchAgents/com.dotfiles.sync.plist"
  mkdir -p "${plist%/*}"
  echo original > "$plist"
  install_configs own --with-preferences
  [ "$(cat "$plist")" = plist ]
  [ -e "$STORE/com.apple.finder" ]
  # Fail just the first tool's move. Its backup must survive for retry.
  stub mv 'if [ "$2" = "$HOME/.vimrc.before-dotfiles" ]; then exit 1; fi
exec /bin/mv "$@"'
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -ne 0 ]
  [[ "$output" == *"Could not restore vim config"* ]]
  [[ "$output" != *"✓ Restored files"* ]]
  cmp "$TEST_DIR/.vimrc.original" "$HOME/.vimrc.before-dotfiles"
  for rel in "${configs[@]:1}"; do
    cmp "$TEST_DIR/${rel##*/}.original" "$HOME/$rel"
  done
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
  [ ! -e "$HOME/.gitconfig" ]
  [ "$(cat "$plist")" = original ]
  grep -q 'launchctl bootstrap .*com.dotfiles.sync.plist' "$LOG"
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = old-config ]
  [ "$(cat "$STORE/com.apple.dock")" = original-dock ]
  [ ! -e "$STORE/com.apple.finder" ]
}

@test "restore returns all four personal configs byte for byte (#1502)" {
  install_configs own
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ]
  for rel in "${configs[@]}"; do
    cmp "$TEST_DIR/${rel##*/}.original" "$HOME/$rel"
    [ ! -L "$HOME/$rel" ]
  done
}

@test "restore keeps and identifies both personal versions (#1502)" {
  install_configs own
  for rel in "${configs[@]}"; do
    rm "$HOME/$rel"
    printf 'new settings\n' > "$HOME/$rel"
  done
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ]
  for rel in "${configs[@]}"; do
    [ "$(cat "$HOME/$rel")" = "new settings" ]
    cmp "$TEST_DIR/${rel##*/}.original" "$HOME/$rel.before-dotfiles"
    [[ "$output" == *"~/$rel "*"~/$rel.before-dotfiles"* ]]
  done
}

@test "restore removes all four fresh configs including dangling links (#1502)" {
  install_configs empty
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ]
  for rel in "${configs[@]}"; do
    [ ! -e "$HOME/$rel" ] && [ ! -L "$HOME/$rel" ] || return 1
  done
}

@test "restore protects edits under newly managed paths and ignores older backups (#1502)" {
  export FRESH_TARGETS=1
  echo older > "$HOME/.tmux.conf.before-dotfiles"
  install_configs empty
  rm "$HOME/.vimrc"
  echo newer > "$HOME/.vimrc"
  echo newer > "$HOME/.config/ghostty/config"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.vimrc")" = newer ]
  [ "$(cat "$HOME/.config/ghostty/config")" = newer ]
  [ "$(cat "$HOME/.tmux.conf.before-dotfiles")" = older ]
  [ ! -e "$HOME/.tmux.conf" ] && [ ! -L "$HOME/.tmux.conf" ]
}

@test "manual restore removes added keys from populated and empty domains (#1125)" {
  echo 1 > "$STORE/host"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --with-preferences
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx changed-autohide "$STORE/com.apple.dock"
  [ -s "$STORE/com.apple.finder" ]
  [ -s "$STORE/com.apple.Spotlight" ]
  [ "$(cat "$STORE/host")" = 0 ]
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
  [ ! -e "$STORE/com.apple.finder" ]
  [ ! -e "$STORE/com.apple.Spotlight" ]
  [ "$(cat "$STORE/host")" = 1 ]
  [[ "$output" == *"0 differ from backup"* ]]
  grep -Fxq com.apple.finder "$XDG_STATE_HOME"/dotfiles/install-backups/*/defaults-absent.txt
}

@test "an export failure stops before apply and never marks user settings absent (#1125)" {
  FAIL_EXPORT=com.apple.dock run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"com.apple.dock"* ]]
  ! grep -q "^chezmoi apply" "$LOG" || false
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
}

@test "restore rejects a damaged snapshot before clearing the domain (#1125)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local dir
  dir="$(ls -d "$XDG_STATE_HOME"/dotfiles/install-backups/*)"
  echo broken > "$dir/defaults/com.apple.dock.plist"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"com.apple.dock"* && "$output" != *"✓ Restored"* ]]
  ! grep -q "^defaults delete com.apple.dock" "$LOG" || false
  [ "$(cat "$STORE/com.apple.dock")" = original-dock ]
}

@test "restore reports a domain that still has added keys after delete succeeds (#1125)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --with-preferences
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  IGNORE_DELETE=com.apple.finder run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not restore settings domains com.apple.finder"* ]]
  [ "$(cat "$STORE/com.apple.dock")" = original-dock ]
}

@test "a failed file backup keeps an unreadable file, restores nothing, and says nothing changed (#1123)" {
  # A root-owned mode-600 file looks like this to the user: tar cannot read it.
  printf 'secret\n' > "$HOME/.gitconfig"; chmod 000 "$HOME/.gitconfig"
  [ ! -r "$HOME/.gitconfig" ] || skip "running as root: mode 000 does not stop tar"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  chmod 600 "$HOME/.gitconfig"
  [ "$status" -eq 1 ]
  [ "$(cat "$HOME/.gitconfig")" = "secret" ] || { echo "$output"; return 1; }
  [[ "$output" == *"Nothing was changed"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"Restored"* && "$output" != *"back to how it was before"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = "old-config" ]
  ! grep -q '^chezmoi apply' "$LOG" || false
  jq -e '.run.ok == false and .run.failed_step == "the file backup"' "$XDG_STATE_HOME/dotfiles/install-receipt.json"
  # The partial backup is gone, so a later "restore" never picks it.
  [ -z "$(ls -A "$XDG_STATE_HOME/dotfiles/install-backups" 2>/dev/null)" ]
}

@test "restore deletes only the paths its archive holds (#1123)" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  mkdir -p "$dir"
  printf 'keep-me\n' > "$HOME/.npmrc"
  printf '.zshrc\n.npmrc\n' > "$dir/present.txt"
  (cd "$HOME" && tar -czf "$dir/files.tar.gz" .zshrc)
  : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  echo "# changed" > "$HOME/.zshrc"
  run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.npmrc")" = "keep-me" ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
  [[ "$output" == *"kept ~/.npmrc: the backup does not hold it"* ]] || { echo "$output"; return 1; }
}

stub_interactive_zsh() {
  if [[ "$OSTYPE" == linux* ]]; then
    # Give zsh a terminal. Skip the host's global completion setup (-d)
    # while still reading the fixture's own .zshrc.
    stub zsh 'printf -v cmd "%q " /bin/zsh -d "$@"
      ZDOTDIR="$TEST_ZDOT" exec script -qec "$cmd" /dev/null >&2'
  else
    stub zsh 'ZDOTDIR="$TEST_ZDOT" exec /bin/zsh "$@"'
  fi
}

@test "verification passes a working zsh whose startup ends with a false test" {
  [ -x /bin/zsh ] || skip "needs /bin/zsh"
  # A real zsh whose last startup line returns 1, like macOS /etc/zshrc
  # outside Terminal.app.
  mkdir -p "$TEST_DIR/zdot"; printf 'false\n' > "$TEST_DIR/zdot/.zshrc"
  export TEST_ZDOT="$TEST_DIR/zdot"
  stub_interactive_zsh
  ZDOTDIR="$TEST_ZDOT" /bin/zsh -i -c exit </dev/null >/dev/null 2>&1 && { echo "fixture zsh exits 0"; return 1; }
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" != *"zsh does not run"* ]]
  [[ "$output" != *"zsh printed errors"* ]] || { echo "$output"; return 1; }
}

@test "verification warns, without a rollback, when zsh prints errors while starting" {
  [ -x /bin/zsh ] || skip "needs /bin/zsh"
  mkdir -p "$TEST_DIR/zdot"; printf 'source /nonexistent-dotfiles-test-file\n' > "$TEST_DIR/zdot/.zshrc"
  export TEST_ZDOT="$TEST_DIR/zdot"
  stub_interactive_zsh
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"! zsh printed errors while starting:"*"nonexistent-dotfiles-test-file"* ]] || { echo "$output"; return 1; }
  [[ "$output" != *"Restoring your previous setup"* ]]
}

@test "verification still fails when zsh cannot run" {
  stub zsh 'exit 127'
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"verification (zsh does not run)"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
}

@test "a failed apply restores too, and --no-macos-defaults leaves settings alone" {
  FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]

  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-macos-defaults
  [ "$status" -eq 0 ]
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
  run bash "$REPO/bin/dotfiles-install" restore < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"--yes"* ]]
  # --help prints the usage, and an unknown flag is no backup ID.
  run bash "$REPO/bin/dotfiles-install" restore --help < /dev/null
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles-install restore"* ]]
  run bash "$REPO/bin/dotfiles-install" restore --bogus --yes < /dev/null
  [ "$status" -eq 2 ]
  [[ "$output" == *"Unknown flag: --bogus"* ]]
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
}

@test "a default install changes no macOS setting; --with-preferences opts in and survives a rerun (#922)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
  [ ! -e "$STORE/com.apple.finder" ]
  grep -qx 'macos_preferences: false' "$HOME/.config/chezmoi/chezmoi.yaml"

  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --with-preferences
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx changed-autohide "$STORE/com.apple.dock"

  # A rerun with no flag keeps the saved yes.
  printf 'original-dock\n' > "$STORE/com.apple.dock"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx 'macos_preferences: true' "$HOME/.config/chezmoi/chezmoi.yaml"
  grep -qx changed-autohide "$STORE/com.apple.dock"

  # --no-macos-defaults saves the no again.
  printf 'original-dock\n' > "$STORE/com.apple.dock"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-macos-defaults
  [ "$status" -eq 0 ]
  grep -qx 'macos_preferences: false' "$HOME/.config/chezmoi/chezmoi.yaml"
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
}

@test "hands off to agentbrew's installer with the user's agentbrew flags" {
  mkdir -p "$TEST_DIR/agentbrew/.git" "$TEST_DIR/agentbrew/scripts"
  printf '#!/bin/bash\necho "agentbrew-install $*" >> "%s"\n' "$LOG" > "$TEST_DIR/agentbrew/scripts/install.sh"
  run bash "$REPO/bin/dotfiles-install" run --yes --agentbrew-dir "$TEST_DIR/agentbrew" --agentbrew-flags "--no-auto-repair"
  [ "$status" -eq 0 ]
  grep -q 'agentbrew-install run --yes --no-auto-repair' "$LOG"
}

@test "preflight installs a missing tool with Homebrew instead of stopping" {
  stub brew "echo \"brew \$*\" >> \"\$LOG\"; [ \"\$1\" = install ] && printf '#!/bin/bash\\nexit 0\\n' > \"$STUBS/\$2\" && chmod +x \"$STUBS/\$2\"; exit 0"
  run env DOTFILES_INSTALL_TOOLS="git e2e-missing-tool" bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -q 'brew install e2e-missing-tool' "$LOG"
  [[ "$output" == *"e2e-missing-tool (installed)"* ]]
}

@test "preflight stops with the fix when Homebrew cannot install a tool" {
  stub brew 'echo "brew $*" >> "$LOG"; exit 1'
  run env DOTFILES_INSTALL_TOOLS="e2e-missing-tool" bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"✗ e2e-missing-tool: brew install e2e-missing-tool"* ]]
  [[ "$output" == *"Nothing was changed"* ]]
}

@test "running the install twice succeeds and leaves the same files" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ]
  local first_zshrc first_gitconfig
  first_zshrc="$(cat "$HOME/.zshrc")"; first_gitconfig="$(cat "$HOME/.gitconfig")"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ]
  [[ "$output" == *"dotfiles is installed"* ]]
  [ "$(cat "$HOME/.zshrc")" = "$first_zshrc" ]
  [ "$(cat "$HOME/.gitconfig")" = "$first_gitconfig" ]
  ls "$XDG_STATE_HOME/dotfiles/install-backups"/*/files.tar.gz >/dev/null
}

@test "optional steps warn instead of failing: a failing doctor --fix and agentbrew installer" {
  stub doctor 'echo "doctor $*" >> "$LOG"; exit 1'
  mkdir -p "$TEST_DIR/agentbrew/.git" "$TEST_DIR/agentbrew/scripts"
  printf '#!/bin/bash\nexit 1\n' > "$TEST_DIR/agentbrew/scripts/install.sh"
  run bash "$REPO/bin/dotfiles-install" run --yes --agentbrew-dir "$TEST_DIR/agentbrew"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Some checks still fail"* ]]
  [[ "$output" == *"agentbrew did not install"* ]]
  [[ "$output" == *"dotfiles is installed"* ]]
}

@test "README quick start offers the one sentence for the agent, and INSTALL.md covers every phase" {
  head -40 "$REPO/README.md" | grep -qF "Install or update dotfiles on this machine by following https://github.com/fyodoriv/dotfiles/blob/HEAD/INSTALL.md"
  # Exactly one agent prompt (#301).
  [ "$(grep -c 'dotfiles on this machine by following\|Install dotfiles by following' "$REPO/README.md")" -eq 1 ]
  for text in "dotfiles-install plan" "dotfiles-install run --yes" "dotfiles-install restore" \
    "full context" "restores the backup by itself" "add or update a test" "dotfiles contribute"; do
    grep -qF "$text" "$REPO/INSTALL.md" || { echo "INSTALL.md missing: $text"; return 1; }
  done
  # Every flag the playbook maps answers to exists in the installer.
  for flag in $(grep -oE -- '--(no-[a-z-]+|profile|name|email|agentbrew-flags)' "$REPO/INSTALL.md" | sort -u); do
    grep -qF -- "$flag" "$REPO/bin/dotfiles-install" || { echo "unknown flag in INSTALL.md: $flag"; return 1; }
  done
  grep -qx 'INSTALL.md' "$REPO/.chezmoiignore"
}

# A local repo with scripts/install.sh that logs its arguments (no network).
make_tool_repo() {
  local src="$TEST_DIR/src-$1"
  mkdir -p "$src/scripts"
  printf '#!/bin/bash\necho "%s-install $*" >> "%s"\n' "$1" "$LOG" > "$src/scripts/install.sh"
  git -C "$src" init -q
  git -C "$src" add -A
  git -C "$src" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null commit -qm init
  git clone -q --bare "$src" "$TEST_DIR/$1.git"
}

@test "chains an extra tool repo (--tool): a read-only clone, then its installer with --tool-flags (#301)" {
  make_tool_repo sidetool
  run env GIT_CONFIG_GLOBAL=/dev/null bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew \
    --tools-dir "$TEST_DIR/tools" --tool "$TEST_DIR/sidetool.git" --tool-flags "--plugin acme"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -d "$TEST_DIR/tools/sidetool/.git" ]
  [ "$(git -C "$TEST_DIR/tools/sidetool" remote get-url --push origin)" = DISABLED ]
  grep -q 'sidetool-install run --yes --plugin acme' "$LOG"
}

@test "the agentbrew clone is read-only too (push URL DISABLED)" {
  make_tool_repo agentbrew
  run env GIT_CONFIG_GLOBAL=/dev/null DOTFILES_INSTALL_AGENTBREW_URL="$TEST_DIR/agentbrew.git" \
    bash "$REPO/bin/dotfiles-install" run --yes --agentbrew-dir "$TEST_DIR/tools/agentbrew"
  [ "$status" -eq 0 ]
  [ "$(git -C "$TEST_DIR/tools/agentbrew" remote get-url --push origin)" = DISABLED ]
}

@test "the install ends with the feedback step, after success and after a failure (#301)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ]
  [[ "$output" == *"agentbrew contribute"* ]]
  [[ "$output" == *"agentbrew report"* ]]
  FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  [[ "$output" == *"agentbrew report"* ]]
}

@test "a --tool whose folder holds another repo is skipped, not run" {
  make_tool_repo agentbrew
  mkdir -p "$TEST_DIR/tools"
  git clone -q "$TEST_DIR/agentbrew.git" "$TEST_DIR/tools/agentbrew"
  make_tool_repo other
  mv "$TEST_DIR/other.git" "$TEST_DIR/elsewhere-agentbrew.git" 2>/dev/null || true
  mkdir -p "$TEST_DIR/x" && mv "$TEST_DIR/elsewhere-agentbrew.git" "$TEST_DIR/x/agentbrew.git"
  run env GIT_CONFIG_GLOBAL=/dev/null bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew \
    --tools-dir "$TEST_DIR/tools" --tool "$TEST_DIR/x/agentbrew.git"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is a clone of another repo; skipped"* ]]
  ! grep -q 'agentbrew-install' "$LOG"
}

@test "a real install records one content-free install event with ok, duration, and the doctor's failing-check count" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_DIR/stats.jsonl"
  echo '{"task":"doctor","timestamp":"2026-01-01T00:00:00Z","fail":9}' > "$DOTFILES_STATS_FILE"
  stub doctor 'echo "{\"task\":\"doctor\",\"timestamp\":\"2026-01-02T00:00:00Z\",\"fail\":2}" >> "$DOTFILES_STATS_FILE"'
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  jq -se '[.[] | select(.task == "install")] | length == 1 and .[0].ok == true and .[0].fail == 2 and (.[0].duration_ms | type) == "number"' "$DOTFILES_STATS_FILE"
}

@test "a real install with a clean doctor fills the README one-command row at the next proof run" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_DIR/stats.jsonl"
  stub doctor 'echo "{\"task\":\"doctor\",\"timestamp\":\"2026-01-02T00:00:00Z\",\"fail\":0}" >> "$DOTFILES_STATS_FILE"'
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run bash "$REPO/scripts/proof.sh" --collect "$TEST_DIR/metrics.json"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  row="$(PROOF_METRICS="$TEST_DIR/metrics.json" bash "$REPO/scripts/proof.sh" --render | grep '^| One command sets up a Mac')"
  [[ "$row" == *" min "* && "$row" == *"1 of 1 install runs"* && "$row" == *"real use"* ]] || { echo "$row"; return 1; }
}

@test "a failed install records an install event with ok false" {
  export DOTFILES_STATS_LOG=1 DOTFILES_STATS_FILE="$TEST_DIR/stats.jsonl"
  FAIL_VERIFY=1 run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 1 ]
  jq -se '[.[] | select(.task == "install")] | length == 1 and .[0].ok == false' "$DOTFILES_STATS_FILE"
}

# ── The telemetry question (docs/observability.md#telemetry) ─────────────
# The question shows only when a key is present. This fake key is never sent.
# No state file means nobody answered.
telemetry_consent() {
  if [ -e "$XDG_STATE_HOME/dotfiles/telemetry.json" ]; then jq -r .consent "$XDG_STATE_HOME/dotfiles/telemetry.json"; else echo unset; fi
}
telemetry_key() { export DOTFILES_POSTHOG_KEY="phc_testFakeKey1" DOTFILES_TELEMETRY_KEY_FILE=/dev/null; }

@test "run with no telemetry key prints nothing about telemetry and asks nothing" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY
  export DOTFILES_TELEMETRY_TTY=1 DOTFILES_POSTHOG_KEY="" DOTFILES_TELEMETRY_KEY_FILE=/dev/null
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | install_run"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  # The checkout path may hold the word, so look for the texts the question
  # and its one-line notices use.
  [[ "$output" != *"elemetry:"* ]] || { echo "$output" | grep -i "telemetry:"; return 1; }
  [[ "$output" != *"dotfiles telemetry"* ]]
  [[ "$output" != *"PostHog"* ]]
  [[ "$output" != *"performance numbers"* ]]
}
install_run() { bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew "$@"; }

@test "run on a terminal asks the telemetry question loudly; y is yes" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY
  export DOTFILES_TELEMETRY_TTY=1
  telemetry_key
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | install_run"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Help make dotfiles faster: share anonymous performance numbers?"* ]]
  [[ "$output" == *'"event": "dotfiles.command"'* ]]
  [[ "$output" == *"never a path, file name, host name, user name"* ]]
  [[ "$output" == *"Share anonymous performance numbers? [Y/n]"* ]]
  [[ "$output" == *"telemetry: on. Thank you. Turn it off any time: dotfiles telemetry off"* ]]
  [ "$(telemetry_consent)" = "yes" ]
  # The question comes before the backup, so it is near the top.
  [[ "${output%%2/6 Back up*}" == *"[Y/n]"* ]]
}

@test "run: Enter is yes, n is no" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY
  export DOTFILES_TELEMETRY_TTY=1
  telemetry_key
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf '\n' | install_run"
  [ "$(telemetry_consent)" = "yes" ]
  rm -f "$XDG_STATE_HOME/dotfiles/telemetry.json"
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'n\n' | install_run"
  [[ "$output" == *"telemetry: off. Nothing is sent. Turn it on any time: dotfiles telemetry on"* ]]
  [ "$(telemetry_consent)" = "no" ]
}

@test "run with no terminal asks nothing and leaves the answer unset" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY DOTFILES_TELEMETRY_TTY
  telemetry_key
  run install_run </dev/null
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"telemetry: not asked (no terminal), so nothing is sent."* ]]
  [[ "$output" != *"[Y/n]"* ]]
  [ "$(telemetry_consent)" = "unset" ]
}

@test "run --no-telemetry, DOTFILES_TELEMETRY=0, and DO_NOT_TRACK record no without a question" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY
  export DOTFILES_TELEMETRY_TTY=1
  telemetry_key
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | install_run --no-telemetry"
  [[ "$output" == *"telemetry: off (--no-telemetry). Nothing is sent."* ]]
  [[ "$output" != *"[Y/n]"* ]]
  [ "$(telemetry_consent)" = "no" ]
  rm -f "$XDG_STATE_HOME/dotfiles/telemetry.json"
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | DOTFILES_TELEMETRY=0 install_run"
  [[ "$output" == *"telemetry: off (DOTFILES_TELEMETRY=0)"* ]]
  [ "$(telemetry_consent)" = "no" ]
  rm -f "$XDG_STATE_HOME/dotfiles/telemetry.json"
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | DO_NOT_TRACK=1 install_run"
  [[ "$output" == *"telemetry: off (DO_NOT_TRACK is set)"* ]]
  [ "$(telemetry_consent)" = "no" ]
}

@test "a second run never asks again and keeps a no" {
  unset CI DO_NOT_TRACK DOTFILES_TELEMETRY
  export DOTFILES_TELEMETRY_TTY=1
  telemetry_key
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'n\n' | install_run"
  [ "$(telemetry_consent)" = "no" ]
  run bash -c "$(declare -f install_run); REPO='$REPO'; printf 'y\n' | install_run"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"telemetry: your answer is no"* ]]
  [[ "$output" != *"[Y/n]"* ]]
  [ "$(telemetry_consent)" = "no" ]
}

@test "first install and reinstall keep SSH hosts, Gradle secrets and Git signing" {
  # Use the real templates and apply, with no OS-changing scripts.
  export XDG_CONFIG_HOME="$HOME/.config" XDG_CACHE_HOME="$HOME/.cache"
  REAL_CHEZMOI="$(PATH="${PATH#*:}" command -v chezmoi)"
  export REAL_CHEZMOI
  export SRC="$TEST_DIR/source"
  mkdir -p "$SRC" "$HOME/.ssh" "$HOME/.gradle"
  cp -R "$REPO/dot_gradle" "$SRC/"
  mkdir "$SRC/private_dot_ssh"
  cp "$REPO/private_dot_ssh/private_config.tmpl" "$SRC/private_dot_ssh/"
  cp "$REPO/dot_gitconfig.tmpl" "$SRC/"
  mkdir "$SRC/.chezmoiscripts" "$SRC/lib"
  cp "$REPO/.chezmoiscripts/run_before_10-gitconfig-user-migrate.sh" "$SRC/.chezmoiscripts/"
  cp "$REPO/lib/gitconfig-user-migrate.sh" "$SRC/lib/"
  printf 'lib\n' > "$SRC/.chezmoiignore"
  cat > "$STUBS/chezmoi" <<'SH'
#!/bin/bash
cmd=$1
shift
shift 2 # --source repo
if [ "$cmd" = init ]; then
  printf 'data:\n  is_enterprise: false\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  exit 0
fi
exec "$REAL_CHEZMOI" "$cmd" --source "$SRC" "$@"
SH
  printf 'Host build.example.com\n  Port 2201\n' > "$HOME/.ssh/config"
  printf 'Host other.example.com\n  Port 2202\n' > "$HOME/.ssh/config.local"
  printf 'signing.password=fixture-only\norg.gradle.parallel = false\n' > "$HOME/.gradle/gradle.properties"
  printf '[include]\n path = ~/.gitconfig.local\n[commit]\n gpgsign = true\n[credential]\n helper = one\n helper = two\n' > "$HOME/.gitconfig"
  printf '[alias]\n demo = status\n' > "$HOME/.gitconfig.local"
  local backup pass file
  for pass in 1 2; do
    run bash "$REPO/bin/dotfiles-install" run --yes --profile core --no-agentbrew --name "Example User"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    [[ "$output" != *fixture-only* ]]
    # OpenSSH resolves ~ against the account home even with -F.
    sed "s|~/.ssh/config.local|$HOME/.ssh/config.local|" "$HOME/.ssh/config" > "$TEST_DIR/config"
    ssh -G -o IgnoreUnknown=UseKeychain -F "$TEST_DIR/config" build.example.com | grep -qx 'port 2201'
    ssh -G -o IgnoreUnknown=UseKeychain -F "$TEST_DIR/config" other.example.com | grep -qx 'port 2202'
    git config -f "$HOME/.gitconfig" --includes --bool commit.gpgsign | grep -qx true
    [ "$(git config -f "$HOME/.gitconfig" --includes --get-all credential.helper)" = $'one\ntwo' ]
    git config -f "$HOME/.gitconfig" --includes user.name | grep -qx 'Example User'
    git config -f "$HOME/.gitconfig" --includes alias.demo | grep -qx status
    [[ "$output" == *"~/.ssh/config"* && "$output" == *"~/.gitconfig"* && "$output" == *"~/.gradle/gradle.properties"* ]]
    for file in .ssh/config.local .gitconfig.local .gradle/gradle.properties; do
      [ "$(perl -e 'printf "%o", (stat $ARGV[0])[2] & 07777' "$HOME/$file")" = 600 ]
    done
    [ "$(grep -c '^Host build.example.com$' "$HOME/.ssh/config.local")" = 1 ]
    grep -qx 'signing.password=fixture-only' "$HOME/.gradle/gradle.properties"
    [ "$(grep -cx 'org.gradle.caching=true' "$HOME/.gradle/gradle.properties")" = 1 ]
    [ "$(grep '^org.gradle.parallel' "$HOME/.gradle/gradle.properties")" = 'org.gradle.parallel = false' ]
    if [ "$pass" = 1 ]; then
      backup="$(bash "$REPO/bin/dotfiles-install" backups)"
      sleep 1 # Backup ids have second resolution.
    fi
  done
  run bash "$REPO/bin/dotfiles-install" restore "$backup" --yes
  [ "$status" -eq 0 ]
  [ "$(cat "$HOME/.ssh/config.local")" = $'Host other.example.com\n  Port 2202' ]
  [ "$(cat "$HOME/.gitconfig.local")" = $'[alias]\n demo = status' ]
  [ "$(cat "$HOME/.gradle/gradle.properties")" = $'signing.password=fixture-only\norg.gradle.parallel = false' ]
}

@test "a failed apply restores Git settings and removes the new local copy" {
  printf '[commit]\n gpgsign = true\n' > "$HOME/.gitconfig"
  FAIL_APPLY=1 run bash "$REPO/bin/dotfiles-install" run --yes --profile core --no-agentbrew
  [ "$status" -eq 1 ]
  grep -q '^chezmoi apply' "$LOG"
  [ ! -e "$HOME/.gitconfig.local" ]
  git config -f "$HOME/.gitconfig" --bool commit.gpgsign | grep -qx true
}

@test "first install leaves a linked local Git config alone and refuses to overwrite" {
  printf '[commit]\n gpgsign = true\n' > "$HOME/.gitconfig"
  printf '[alias]\n demo = status\n' > "$HOME/aliases"
  ln -s aliases "$HOME/.gitconfig.local"
  run bash "$REPO/bin/dotfiles-install" run --yes --profile core --no-agentbrew
  [ "$status" -eq 1 ]
  ! grep -q '^chezmoi apply' "$LOG" || false
  [ "$(readlink "$HOME/.gitconfig.local")" = aliases ]
  [ "$(cat "$HOME/aliases")" = $'[alias]\n demo = status' ]
  git config -f "$HOME/.gitconfig" --bool commit.gpgsign | grep -qx true
}

@test "restore keeps newer schedule opt-outs and drops retired job definitions" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  local agents="$HOME/Library/LaunchAgents" label path
  mkdir -p "$dir" "$agents"
  printf 'data:\n  profile: full\n  auto_sync: false\n  auto_upgrade: false\n  morning_schedule: false\n  git_maintenance: false\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  printf 'data:\n  profile: full\n  auto_sync: true\n  auto_upgrade: true\n  morning_schedule: true\n' > "$dir/chezmoi.yaml"
  stub chezmoi '
    if [ "${2:-}" = --config ] && yq -e ".data.auto_sync == true" "$3" >/dev/null; then
      echo "true true true full true"
    else
      echo "false false false full false"
    fi'
  for label in app-priority claude-remote-control dotfiles-sync tooling-sync dotfiles-upgrade morning gui-path; do
    path="Library/LaunchAgents/com.dotfiles.$label.plist"
    printf '%s\n' "$path" >> "$dir/launchagents.txt"
    printf 'plist\n' > "$HOME/$path"
  done
  cp "$dir/launchagents.txt" "$dir/present.txt"
  (cd "$HOME" && tar -czf "$dir/files.tar.gz" -T "$dir/launchagents.txt")
  : > "$dir/absent.txt"
  : > "$dir/defaults-absent.txt"

  run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(printf '%s\n' "$agents"/*.plist)" = "$agents/com.dotfiles.gui-path.plist" ]
  [ "$(grep -c '^launchctl bootstrap ' "$LOG")" -eq 1 ]
  for label in auto_sync auto_upgrade morning_schedule git_maintenance; do
    [ "$(yq ".data.$label" "$HOME/.config/chezmoi/chezmoi.yaml")" = false ]
  done
}

@test "restore stops before touching files or jobs when either config is unreadable" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  mkdir -p "$dir" "$TEST_DIR/backup-home/.config/chezmoi"
  printf 'data:\n  profile: full\n  auto_sync: true\n  auto_upgrade: false\n  morning_schedule: false\n  git_maintenance: true\n' > "$TEST_DIR/backup-home/.config/chezmoi/chezmoi.yaml"
  cp "$TEST_DIR/backup-home/.config/chezmoi/chezmoi.yaml" "$dir/chezmoi.yaml"
  printf '.config/chezmoi/chezmoi.yaml\n' > "$dir/present.txt"
  tar -czf "$dir/files.tar.gz" -C "$TEST_DIR/backup-home" .config/chezmoi/chezmoi.yaml
  : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  stub chezmoi '
    config=Current
    [ "${2:-}" != --config ] || config=Backup
    [ "$config" != "$UNREADABLE_CONFIG" ] || exit 1
    echo "true false false full true"'

  mkdir -p "$HOME/Library/LaunchAgents"
  printf 'installed\n' > "$HOME/Library/LaunchAgents/com.dotfiles.dotfiles-sync.plist"
  local config
  for config in Current Backup; do
    UNREADABLE_CONFIG="$config" run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
    [ "$status" -eq 1 ]
    [[ "$output" == *"$config chezmoi config could not be read"* ]]
    [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = old-config ]
    [ "$(cat "$HOME/Library/LaunchAgents/com.dotfiles.dotfiles-sync.plist")" = installed ]
    ! grep -q '^launchctl ' "$LOG"
  done
}

path_without_yq() {
  local no_yq="$1" d f
  mkdir -p "$no_yq"
  for d in "$STUBS" /usr/local/bin /opt/homebrew/bin /usr/bin /bin; do
    [ -d "$d" ] || continue
    for f in "$d"/*; do
      [ -x "$f" ] && [ ! -e "$no_yq/${f##*/}" ] || continue
      [ "${f##*/}" = yq ] && continue
      ln -s "$f" "$no_yq/${f##*/}"
    done
  done
}

@test "restore checks for yq before extracting any file" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  mkdir -p "$dir"
  printf 'data:\n  profile: full\n  auto_sync: true\n' > "$dir/chezmoi.yaml"
  printf '.zshrc\n' > "$dir/present.txt"
  mkdir -p "$TEST_DIR/backup-home"
  echo "# backup zshrc" > "$TEST_DIR/backup-home/.zshrc"
  tar -czf "$dir/files.tar.gz" -C "$TEST_DIR/backup-home" .zshrc
  : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  printf 'data:\n  auto_sync: false\n' > "$HOME/.config/chezmoi/chezmoi.yaml"
  stub chezmoi '
    if [ "${2:-}" = --config ]; then
      echo "true false false full true"
    else
      echo "false false false full false"
    fi'
  local no_yq="$TEST_DIR/no-yq"
  path_without_yq "$no_yq"
  run env PATH="$no_yq" bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 1 ]
  [[ "$output" == *"yq is required to preserve your newer schedule opt-outs during restore"* ]]
  [[ "$output" == *"Nothing was changed"* ]]
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
}

# ── Install checklist (#1208) ────────────────────────────────────────

@test "plan --with-preferences shows each defaults key as current → new; plan alone lists the checklist items" {
  run bash "$REPO/bin/dotfiles-install" plan --with-preferences
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"macOS preferences it would change (current → new)"* ]]
  [[ "$output" == *"NSWindowResizeTime: "*"→ 0.001"* ]]
  [[ "$output" == *"Why each prompt appears"* ]]
  run bash "$REPO/bin/dotfiles-install" plan
  [[ "$output" != *"macOS preferences it would change"* ]]
  [[ "$output" == *"Nothing below is on until you check it"* ]]
  [[ "$output" == *"You lose"* ]]
}

@test "run --checklist saves each choice as a settings key after init, and the chosen groups apply" {
  stub config 'echo "config $*" >> "$LOG"'
  export DOTFILES_INSTALL_CONFIG="$STUBS/config"
  # 1 = core defaults on; the rest stay off.
  run bash -c "printf '1\n\n' | bash '$REPO/bin/dotfiles-install' run --yes --no-agentbrew --no-telemetry --checklist"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Choose what to change"* ]]
  [[ "$output" == *"Checklist took "* ]]
  grep -qx 'macos_preferences: true' "$HOME/.config/chezmoi/chezmoi.yaml"
  grep -q '^config set macos_groups_off power,defaults-visual' "$LOG"
  if grep '^config set macos_groups_off' "$LOG" | grep -q 'defaults-core'; then echo "core defaults were checked, so they must not be in the off list"; return 1; fi
  grep -q '^config set launchagents_off load-sampler,agent-scratch-prune' "$LOG"
  grep -qx 'config set auto_sync false' "$LOG"
  # The settings are saved after chezmoi init and before apply.
  [ "$(grep -n '^chezmoi init' "$LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n '^config set macos_groups_off' "$LOG" | head -1 | cut -d: -f1)" ]
  [ "$(grep -n '^config set macos_groups_off' "$LOG" | head -1 | cut -d: -f1)" -lt "$(grep -n '^chezmoi apply' "$LOG" | head -1 | cut -d: -f1)" ]
}

@test "run --checklist with nothing checked saves macos_preferences false" {
  stub config 'echo "config $*" >> "$LOG"'
  export DOTFILES_INSTALL_CONFIG="$STUBS/config"
  run bash -c "printf '\n' | bash '$REPO/bin/dotfiles-install' run --yes --no-agentbrew --no-telemetry --checklist"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx 'macos_preferences: false' "$HOME/.config/chezmoi/chezmoi.yaml"
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
}

@test "a new Mac (no chezmoi config) starts with optional background jobs off; --with-launchagents keeps them" {
  stub config 'echo "config $*" >> "$LOG"'
  export DOTFILES_INSTALL_CONFIG="$STUBS/config"
  rm -f "$HOME/.config/chezmoi/chezmoi.yaml"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"New Mac: optional background jobs stay off"* ]]
  grep -q '^config set launchagents_off load-sampler,agent-scratch-prune,pmset-drift-watch' "$LOG"
  : > "$LOG"
  rm -f "$HOME/.config/chezmoi/chezmoi.yaml"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry --with-launchagents
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  if grep -q '^config set' "$LOG"; then cat "$LOG"; return 1; fi
}

@test "a rerun with a saved config and no terminal changes no checklist setting" {
  stub config 'echo "config $*" >> "$LOG"'
  export DOTFILES_INSTALL_CONFIG="$STUBS/config"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  if grep -q '^config set' "$LOG"; then cat "$LOG"; return 1; fi
  [[ "$output" != *"Choose what to change"* ]]
}

@test "restore --group macos-defaults puts back only the macOS defaults (#1208)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry --with-preferences
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx changed-autohide "$STORE/com.apple.dock"
  [ "$(cat "$HOME/.zshrc")" = "# dotfiles zshrc" ]
  # Edit a managed file after the install; a full restore would undo it.
  printf '# my later edit\n' > "$HOME/.zshrc"
  run bash "$REPO/bin/dotfiles-install" restore --group macos-defaults --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"Restored only the macOS defaults"* ]]
  [ "$(cat "$STORE/com.apple.dock")" = "original-dock" ]
  [ "$(cat "$HOME/.zshrc")" = "# my later edit" ]
  grep -q 'macos_preferences: true' "$HOME/.config/chezmoi/chezmoi.yaml"
}

@test "restore --group rejects an unknown group and changes nothing" {
  run bash "$REPO/bin/dotfiles-install" restore --group power --yes
  [ "$status" -eq 2 ]
  [[ "$output" == *"Groups you can restore alone: macos-defaults"* ]]
}

@test "restore without an id skips a backup without files (#1676)" {
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  mkdir -p "$XDG_STATE_HOME/dotfiles/install-backups/99999999-999999"
  run bash "$REPO/bin/dotfiles-install" restore --yes
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.zshrc")" = "# my zshrc" ]
}

# A cp that fails when the chezmoi config is the source (1) or the target (2).
fail_config_copy() {
  stub cp "[ \"\${$1:-}\" != \"\$HOME/.config/chezmoi/chezmoi.yaml\" ] || exit 1
exec /bin/cp \"\$@\""
}

@test "a config that cannot be copied stops the run and stays (#1676)" {
  fail_config_copy 1
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = "old-config" ] || { echo "$output"; return 1; }
  [ -z "$(ls -A "$XDG_STATE_HOME/dotfiles/install-backups")" ]
}

@test "a config that cannot be put back keeps the backup folder (#1676)" {
  fail_config_copy 2
  run env FAIL_INIT=1 bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [ -e "$HOME/.config/chezmoi/chezmoi.yaml" ] || { echo "$output"; return 1; }
  [ "$(cat "$XDG_STATE_HOME"/dotfiles/install-backups/*/chezmoi.yaml)" = "old-config" ]
}

@test "a second install in the same second stops and leaves the first folder (#1676)" {
  stub date '[ "$*" != "+%Y%m%d-%H%M%S" ] || { echo 20260101-000000; exit 0; }
exec /bin/date "$@"'
  local first="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  mkdir -p "$first"; echo mine > "$first/present.txt"
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -ne 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"another install may have started"* ]] || { echo "$output"; return 1; }
  [ "$(cat "$first/present.txt")" = mine ]
}

@test "a run that stops before the backup is complete leaves no backup folder (#1676)" {
  local root="$XDG_STATE_HOME/dotfiles/install-backups" stop
  for stop in FAIL_INIT STOP_AT_MANAGED; do
    run env "$stop=1" bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
    [ "$status" -ne 0 ] || { echo "$stop: $output"; return 1; }
    [ -z "$(ls -A "$root" 2>/dev/null)" ] || { echo "$stop left: $(ls "$root")"; return 1; }
    [ "$(cat "$HOME/.config/chezmoi/chezmoi.yaml")" = "old-config" ] || { echo "$stop changed the config"; return 1; }
    [[ "$output" != *"Automatic restore failed"* ]] || { echo "$output"; return 1; }
  done
  run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "fresh checklist loads rows after installing jq and keeps jobs off on Enter (#1724)" {
  export REAL_JQ DOTFILES_INSTALL_CONFIG="$STUBS/config"
  REAL_JQ="$(command -v jq)"
  rm -f "$HOME/.config/chezmoi/chezmoi.yaml" "$DOTFILES_BREW_PREFIX/bin/jq"
  stub config 'echo "config $*" >> "$LOG"'
  stub jq 'test -x "$DOTFILES_BREW_PREFIX/bin/jq" || exit 127
    exec "$REAL_JQ" "$@"'
  stub brew 'echo "brew $*" >> "$LOG"
    if IFS= read -r answer; then echo "brew read checklist input" >> "$LOG"; fi
    if [ "$*" = "install jq" ]; then ln -s "$REAL_JQ" "$DOTFILES_BREW_PREFIX/bin/jq"; fi'
  run bash "$REPO/bin/dotfiles-install" run --yes --profile full --no-agentbrew --no-telemetry --checklist <<< ""
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx 'brew install jq' "$LOG"
  if grep -qx 'brew read checklist input' "$LOG"; then return 1; fi
  [[ "$output" == *"1. [ ]"* ]]
  grep -q '^config set launchagents_off load-sampler,agent-scratch-prune' "$LOG"
}

@test "an empty or unreadable checklist stops before accepting answers (#1724)" {
  export DOTFILES_INSTALL_CHOICES="$TEST_DIR/choices.json"
  for data in '{"items":[]}' 'invalid'; do
    printf '%s\n' "$data" > "$DOTFILES_INSTALL_CHOICES"
    run bash "$REPO/bin/dotfiles-install" run --yes --no-agentbrew --no-telemetry --checklist <<< ""
    [ "$status" -ne 0 ]
    [[ "$output" == *"Cannot load the install checklist"* ]]
    [[ "$output" != *"Enter to continue"* ]]
    if grep -q '^chezmoi init' "$LOG"; then return 1; fi
  done
}

@test "fresh install gets yq and saves job exclusions before applying" {
  export XDG_CONFIG_HOME="$HOME/.config" REAL_YQ
  REAL_YQ="$(command -v yq)"
  rm -f "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  stub brew 'echo "brew $*" >> "$LOG"
    if [ "$*" = "install yq" ]; then ln -s "$REAL_YQ" "$PATH/yq"; fi'
  local tools="$TEST_DIR/tools"
  path_without_yq "$tools"
  run env PATH="$tools" bash "$REPO/bin/dotfiles-install" run --yes --no-checklist --no-agentbrew --no-telemetry
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  grep -qx 'brew install yq' "$LOG"
  yq -e '.data.launchagents_off[] | select(. == "load-sampler")' "$XDG_CONFIG_HOME/chezmoi/chezmoi.yaml"
  grep -q '^chezmoi apply ' "$LOG"
}

@test "a failed choice save stops a fresh install before apply" {
  rm -f "$HOME/.config/chezmoi/chezmoi.yaml"
  stub config 'exit 1'
  run env DOTFILES_INSTALL_CONFIG="$STUBS/config" bash "$REPO/bin/dotfiles-install" run --yes --no-checklist --no-agentbrew --no-telemetry
  [ "$status" -ne 0 ]
  if grep -q '^chezmoi apply ' "$LOG"; then return 1; fi
}

@test "restore keeps opt-outs of the config it replaces under another XDG_CONFIG_HOME (#1766)" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  local config="$HOME/.config/chezmoi/chezmoi.yaml" other="$TEST_DIR/other-config"
  mkdir -p "$dir" "$other/chezmoi"
  printf 'data:\n  auto_sync: false\n' > "$config"
  printf 'data:\n  auto_sync: true\n' > "$other/chezmoi/chezmoi.yaml"
  printf 'data:\n  auto_sync: true\n' > "$dir/chezmoi.yaml"
  printf '%s\n' "$config" > "$dir/config-path"
  stub chezmoi 'cfg="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi/chezmoi.yaml"
    [ "${2:-}" != --config ] || cfg="$3"
    if grep -q "auto_sync: true" "$cfg"; then echo "true false false core true"
    else echo "false false false core true"; fi'
  : > "$dir/present.txt"; : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  tar -czf "$dir/files.tar.gz" -T /dev/null

  XDG_CONFIG_HOME="$other" run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(yq '.data.auto_sync' "$config")" = false ] || { echo "$output"; cat "$config"; return 1; }
}

# The config is a link to personal.yaml. $1 is the target the backup recorded:
# empty for a config that was not a link then. $2 and $3 are the config now and
# in the backup.
restore_linked_config() {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  local config="$HOME/.config/chezmoi/chezmoi.yaml"
  mkdir -p "$dir"
  printf '%b\n' "${2:-new-config}" > "$TEST_DIR/personal.yaml"
  rm -f "$config"; ln -s "$TEST_DIR/personal.yaml" "$config"
  [ -z "$1" ] || printf '%s\n' "$1" > "$dir/config-link"
  printf '%b\n' "${3:-old-config}" > "$dir/chezmoi.yaml"
  printf '%s\n' "$config" > "$dir/config-path"
  printf '.config/chezmoi/chezmoi.yaml\n' > "$dir/present.txt"
  : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  (cd "$HOME" && tar -czf "$dir/files.tar.gz" .config/chezmoi/chezmoi.yaml)

  run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(readlink "$config")" = "$TEST_DIR/personal.yaml" ] || { echo "$output"; return 1; }
}

@test "restore writes through a config link that did not change (#1766)" {
  restore_linked_config "$TEST_DIR/personal.yaml"
  [ "$(cat "$TEST_DIR/personal.yaml")" = old-config ] || { echo "$output"; return 1; }
  [[ "${lines[${#lines[@]}-1]}" == *"Restored files"* ]] || { echo "$output"; return 1; }
}

@test "restore writes through an unchanged config link and keeps a schedule off (#1766)" {
  stub chezmoi 'cfg="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi/chezmoi.yaml"
    [ "${2:-}" != --config ] || cfg="$3"
    if grep -q "auto_sync: true" "$cfg"; then echo "true false false core true"
    else echo "false false false core true"; fi'
  restore_linked_config "$TEST_DIR/personal.yaml" 'data:\n  auto_sync: false' 'data:\n  auto_sync: true\nfrom: backup'
  [ "$(yq '.from' "$TEST_DIR/personal.yaml")" = backup ] || { echo "$output"; cat "$TEST_DIR/personal.yaml"; return 1; }
  [ "$(yq '.data.auto_sync' "$TEST_DIR/personal.yaml")" = false ] || { echo "$output"; cat "$TEST_DIR/personal.yaml"; return 1; }
}

@test "restore keeps a config link made after the backup (#1766)" {
  restore_linked_config ""
  [ "$(cat "$TEST_DIR/personal.yaml")" = new-config ] || { echo "$output"; return 1; }
  [[ "${lines[${#lines[@]}-1]}" != *"Restored files"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"new or changed link"* ]] || { echo "$output"; return 1; }
}

@test "restore keeps a config link that now has another target (#1766)" {
  restore_linked_config "$TEST_DIR/first.yaml"
  [ "$(cat "$TEST_DIR/personal.yaml")" = new-config ] || { echo "$output"; return 1; }
  [[ "${lines[${#lines[@]}-1]}" != *"Restored files"* ]] || { echo "$output"; return 1; }
  [[ "$output" == *"new or changed link"* ]] || { echo "$output"; return 1; }
}

@test "restore does not write through a config that is a link to a personal file (#1766)" {
  local dir="$XDG_STATE_HOME/dotfiles/install-backups/20260101-000000"
  local config="$HOME/.config/chezmoi/chezmoi.yaml" other="$TEST_DIR/other-config"
  mkdir -p "$dir" "$other/chezmoi"
  printf 'data:\n  auto_sync: true\n# mine\n' > "$TEST_DIR/personal.yaml"
  rm -f "$config"; ln -s "$TEST_DIR/personal.yaml" "$config"
  printf 'data:\n  auto_sync: false\n' > "$other/chezmoi/chezmoi.yaml"
  printf 'data:\n  auto_sync: true\n' > "$dir/chezmoi.yaml"
  printf '%s\n' "$config" > "$dir/config-path"
  stub chezmoi 'cfg="${XDG_CONFIG_HOME:-$HOME/.config}/chezmoi/chezmoi.yaml"
    [ "${2:-}" != --config ] || cfg="$3"
    if grep -q "auto_sync: true" "$cfg"; then echo "true false false core true"
    else echo "false false false core true"; fi'
  : > "$dir/present.txt"; : > "$dir/absent.txt"; : > "$dir/launchagents.txt"; : > "$dir/defaults-absent.txt"
  tar -czf "$dir/files.tar.gz" -T /dev/null

  XDG_CONFIG_HOME="$other" run bash "$REPO/bin/dotfiles-install" restore --yes 20260101-000000
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ -L "$config" ] || { echo "$output"; return 1; }
  [ "$(cat "$TEST_DIR/personal.yaml")" = "$(printf 'data:\n  auto_sync: true\n# mine')" ] || { cat "$TEST_DIR/personal.yaml"; return 1; }
  [[ "$output" == *"restore does not write through it"* ]] || { echo "$output"; return 1; }
}
