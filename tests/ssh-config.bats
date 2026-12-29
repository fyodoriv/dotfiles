#!/usr/bin/env bats

check_local_overrides() {
  local dir="$BATS_TEST_TMPDIR" repo="$BATS_TEST_DIRNAME/.."
  printf 'Host *\n    Port 2222\n    ConnectTimeout 7\n' > "$dir/config.local"
  printf 'Host other.example.com\n    ConnectTimeout 9\n' > "$dir/config.enterprise"

  HOME="$dir" chezmoi execute-template --source "$repo" --override-data "$1" \
    < "$repo/private_dot_ssh/private_config.tmpl" > "$dir/rendered"
  # OpenSSH resolves user includes against the account home, even with -F.
  sed -e "s|Include ~/.ssh/config\.local|Include \"$dir/config.local\"|" \
      -e "s|Include config\.enterprise[*]|Include \"$dir/config.enterprise*\"|" \
      "$dir/rendered" > "$dir/config"

  # Linux OpenSSH does not recognize the macOS UseKeychain option.
  run ssh -G -o IgnoreUnknown=UseKeychain -F "$dir/config" other.example.com
  [ "$status" -eq 0 ]
  grep -E '^(port|connecttimeout) ' <<< "$output"
  grep -qx 'port 2222' <<< "$output"
  grep -qx "connecttimeout $2" <<< "$output"
}

@test "enterprise SSH and recovery use the hostname saved by setup" {
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config"
  unset DOTFILES_GHE_SSH_HOST
  mkdir -p "$XDG_CONFIG_HOME/chezmoi"
  printf '[data]\nis_enterprise = true\ngithub_enterprise_host = "github.team.example.com"\n' > "$XDG_CONFIG_HOME/chezmoi/chezmoi.toml"
  chezmoi execute-template < "$BATS_TEST_DIRNAME/../private_dot_ssh/private_config.tmpl" > "$HOME/rendered"
  grep -Fx 'Host github.team.example.com' "$HOME/rendered"
  sed '/^Include /d' "$HOME/rendered" > "$HOME/isolated"
  ssh -G -o IgnoreUnknown=UseKeychain -F "$HOME/isolated" github.team.example.com > "$HOME/effective"
  grep -Fx 'serveraliveinterval 30' "$HOME/effective"
  source "$BATS_TEST_DIRNAME/../lib/heal-stuck-agents.sh"
  [ "$(dotfiles_heal_ghe_ssh_host)" = github.team.example.com ]

  printf 'ghe_ssh_host = "ssh.example.com"\n' >> "$XDG_CONFIG_HOME/chezmoi/chezmoi.toml"
  chezmoi execute-template < "$BATS_TEST_DIRNAME/../private_dot_ssh/private_config.tmpl" > "$HOME/rendered"
  grep -Fx 'Host ssh.example.com' "$HOME/rendered"
  [ "$(dotfiles_heal_ghe_ssh_host)" = ssh.example.com ]

  printf '[data]\nis_enterprise = false\ngithub_enterprise_host = "github.example.com"\n' > "$XDG_CONFIG_HOME/chezmoi/chezmoi.toml"
  run dotfiles_heal_ghe_ssh_host
  [ "$status" -eq 1 ]
  [ -z "$output" ]
}

@test "SSH local settings apply outside GitHub and precede defaults" {
  check_local_overrides '{"is_enterprise":false}' 7
}

@test "SSH local settings apply outside GitHub Enterprise and respect its overlay" {
  check_local_overrides '{"is_enterprise":true,"ghe_ssh_host":"github.example.com"}' 9
}

setup_headless_ssh_apply() {
  local repo="$BATS_TEST_DIRNAME/.."
  APPLY_SOURCE="$BATS_TEST_TMPDIR/source"
  export HOME="$BATS_TEST_TMPDIR/home"
  export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
  export XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache"
  mkdir -p "$XDG_CONFIG_HOME/chezmoi" "$APPLY_SOURCE/bin" "$APPLY_SOURCE/lib" "$APPLY_SOURCE/private_dot_ssh"
  printf 'destDir = "%s"\n[data]\nis_enterprise = false\n' "$HOME" > "$XDG_CONFIG_HOME/chezmoi/chezmoi.toml"
  cp "$repo/bin/dotfiles" "$APPLY_SOURCE/bin/"
  cp "$repo/lib/colors.sh" "$repo/lib/lock.sh" "$repo/lib/apply-state.sh" "$APPLY_SOURCE/lib/"
  cp "$repo/private_dot_ssh/private_config.tmpl" "$APPLY_SOURCE/private_dot_ssh/"
  printf 'bin\nlib\n' > "$APPLY_SOURCE/.chezmoiignore"
  printf 'before\n' > "$APPLY_SOURCE/dot_zz_apply_fixture"
  headless_ssh_apply
  SSH_CONFIG="$HOME/.ssh/config"
  printf 'Include config.fixture\n' > "$BATS_TEST_TMPDIR/with-include"
  cat "$SSH_CONFIG" >> "$BATS_TEST_TMPDIR/with-include"
  cat "$BATS_TEST_TMPDIR/with-include" > "$SSH_CONFIG"
}

headless_ssh_apply() {
  env -i PATH="$PATH" HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" \
    XDG_DATA_HOME="$XDG_DATA_HOME" XDG_STATE_HOME="$XDG_STATE_HOME" XDG_CACHE_HOME="$XDG_CACHE_HOME" \
    "$APPLY_SOURCE/bin/dotfiles" apply --no-tty --no-fix
}

@test "headless dotfiles apply keeps an extra leading SSH Include and applies other files" {
  setup_headless_ssh_apply
  printf 'after\n' > "$APPLY_SOURCE/dot_zz_apply_fixture"

  run headless_ssh_apply

  [ "$status" -eq 0 ] || { printf '%s\n' "$output"; return 1; }
  cmp "$BATS_TEST_TMPDIR/with-include" "$SSH_CONFIG"
  [ "$(cat "$HOME/.zz_apply_fixture")" = after ]
}

@test "headless dotfiles apply reports a different SSH edit even with the extra Include" {
  setup_headless_ssh_apply
  sed 's/ConnectTimeout 15/ConnectTimeout 99/' "$SSH_CONFIG" > "$BATS_TEST_TMPDIR/with-drift"
  cat "$BATS_TEST_TMPDIR/with-drift" > "$SSH_CONFIG"

  run headless_ssh_apply

  [ "$status" -ne 0 ]
  [[ "$output" == *".ssh/config"* || "$output" == *TTY* ]]
  cmp "$BATS_TEST_TMPDIR/with-drift" "$SSH_CONFIG"
}
