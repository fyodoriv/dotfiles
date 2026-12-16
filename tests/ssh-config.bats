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

@test "SSH local settings apply outside GitHub and precede defaults" {
  check_local_overrides '{"is_enterprise":false}' 7
}

@test "SSH local settings apply outside GitHub Enterprise and respect its overlay" {
  check_local_overrides '{"is_enterprise":true,"ghe_ssh_host":"github.example.com"}' 9
}
