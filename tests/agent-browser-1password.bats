#!/usr/bin/env bats
# bin/agent-browser-1password puts the 1Password extension in a browser that
# code starts: `seed` writes the External Extensions file and copies the
# native messaging manifest; `enable` turns the installed extension on over
# CDP. No test starts a browser: a fake curl stands in for the CDP port.

SCRIPT="$BATS_TEST_DIRNAME/../bin/agent-browser-1password"
EXT_ID="aeblfdkhhhdcdjpifhhbdiojplfjncoa"

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME" "$TEST_DIR/bin"
  export AGENT_BROWSER_1PASSWORD_HOST_MANIFEST="$TEST_DIR/host.json"
  printf '{"name": "com.1password.1password", "path": "/fake/host"}\n' > "$AGENT_BROWSER_1PASSWORD_HOST_MANIFEST"
  export CURL_LOG="$TEST_DIR/curl.log"
  printf '#!/bin/bash\necho "$*" >> "$CURL_LOG"\nexit 7\n' > "$TEST_DIR/bin/curl"
  chmod +x "$TEST_DIR/bin/curl"
  export PATH="$TEST_DIR/bin:$PATH"
  unset AGENT_BROWSER_1PASSWORD
}

teardown() { rm -rf "$TEST_DIR"; }

@test "seed makes Chrome install 1Password from the Web Store and reach the desktop app" {
  run "$SCRIPT" seed "$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  seed_file="$TEST_DIR/profile/External Extensions/$EXT_ID.json"
  [ "$(jq -r .external_update_url "$seed_file")" = "https://clients2.google.com/service/update2/crx" ]
  cmp "$AGENT_BROWSER_1PASSWORD_HOST_MANIFEST" "$TEST_DIR/profile/NativeMessagingHosts/com.1password.1password.json"
}

@test "seed works twice and refreshes the manifest copy" {
  "$SCRIPT" seed "$TEST_DIR/profile"
  printf '{"name": "com.1password.1password", "path": "/fake/new-host"}\n' > "$AGENT_BROWSER_1PASSWORD_HOST_MANIFEST"
  run "$SCRIPT" seed "$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  grep -q new-host "$TEST_DIR/profile/NativeMessagingHosts/com.1password.1password.json"
}

@test "seed does nothing on a Mac without the 1Password manifest" {
  rm "$AGENT_BROWSER_1PASSWORD_HOST_MANIFEST"
  run "$SCRIPT" seed "$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/profile" ]
}

@test "the default manifest is the one in the person's own Chrome" {
  unset AGENT_BROWSER_1PASSWORD_HOST_MANIFEST
  own="$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  mkdir -p "$own"
  printf '{"name": "own"}\n' > "$own/com.1password.1password.json"
  run "$SCRIPT" seed "$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  cmp "$own/com.1password.1password.json" "$TEST_DIR/profile/NativeMessagingHosts/com.1password.1password.json"
}

@test "AGENT_BROWSER_1PASSWORD=0 turns seed and enable off" {
  export AGENT_BROWSER_1PASSWORD=0
  run "$SCRIPT" seed "$TEST_DIR/profile"
  [ "$status" -eq 0 ]
  [ ! -e "$TEST_DIR/profile" ]
  run "$SCRIPT" enable 9399
  [ "$status" -eq 0 ]
  [ ! -e "$CURL_LOG" ]
}

@test "enable does nothing on a Mac without the 1Password manifest" {
  rm "$AGENT_BROWSER_1PASSWORD_HOST_MANIFEST"
  run "$SCRIPT" enable 9399
  [ "$status" -eq 0 ]
  [ ! -e "$CURL_LOG" ]
}

@test "enable exits 1 when the CDP port never answers" {
  export AGENT_BROWSER_1PASSWORD_CDP_WAIT=1
  run "$SCRIPT" enable 9399
  [ "$status" -eq 1 ]
  [[ "$output" == *"Chrome CDP on port 9399 did not answer in 1 s"* ]]
  grep -q "http://127.0.0.1:9399/json/version" "$CURL_LOG"
}

@test "usage errors exit 2" {
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  run "$SCRIPT" seed
  [ "$status" -eq 2 ]
  run "$SCRIPT" enable not-a-port
  [ "$status" -eq 2 ]
}

# Chrome installs nothing from External Extensions with these flags (checked
# live with Chrome 159 on 2026-12-20).
@test "no agent browser launch passes a flag that blocks the extension install" {
  root="$BATS_TEST_DIRNAME/.."
  for file in launchagents/com.dotfiles.agent-browser-chrome.plist.tmpl mise/config.owner.toml bin/temp-browser; do
    for flag in --disable-background-networking --disable-component-update --disable-default-apps --disable-extensions; do
      if grep -n -- "$flag" "$root/$file"; then
        echo "$file passes $flag"
        return 1
      fi
    done
  done
}
