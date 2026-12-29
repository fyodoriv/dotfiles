#!/usr/bin/env bats
# Functional tests for modules/security/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"

  mkdir -p "$TEST_HOME/.ssh" "$TEST_DIR/fakebin"
  # Before any shim runs: dotfiles-link-*-shim also links into $HOME/.local/bin,
  # so with the real HOME this setup put its echo stubs on the real PATH.
  export HOME="$TEST_HOME"
  mkdir -p "$TEST_DOTFILES/lib"
  mkdir -p "$TEST_DOTFILES/bin"
  cp "$BATS_TEST_DIRNAME/../lib/brew-bottle-audit.sh" "$TEST_DOTFILES/lib/brew-bottle-audit.sh"
  cp "$BATS_TEST_DIRNAME/../lib/gitleaks.py" "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../.gitleaks.toml" "$TEST_DOTFILES/"
  cp "$BATS_TEST_DIRNAME/../lib/heal-stuck-agents.sh" "$TEST_DOTFILES/lib/heal-stuck-agents.sh"
  cp "$BATS_TEST_DIRNAME/../lib/dotfiles-endpoint-paths.sh" "$TEST_DOTFILES/lib/dotfiles-endpoint-paths.sh"
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../lib/"{dotfiles-source-dir,launchagent-preferences}.sh "$TEST_DOTFILES/lib/"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-curl-shim" "$TEST_DOTFILES/bin/dotfiles-link-curl-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-jq-shim" "$TEST_DOTFILES/bin/dotfiles-link-jq-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-python-shim" "$TEST_DOTFILES/bin/dotfiles-link-python-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-grep-shim" "$TEST_DOTFILES/bin/dotfiles-link-grep-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-perl-shim" "$TEST_DOTFILES/bin/dotfiles-link-perl-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-find-shim" "$TEST_DOTFILES/bin/dotfiles-link-find-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-sed-shim" "$TEST_DOTFILES/bin/dotfiles-link-sed-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-awk-shim" "$TEST_DOTFILES/bin/dotfiles-link-awk-shim"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-link-git-shim" "$TEST_DOTFILES/bin/dotfiles-link-git-shim"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-link-curl-shim" "$TEST_DOTFILES/bin/dotfiles-link-jq-shim" "$TEST_DOTFILES/bin/dotfiles-link-python-shim" "$TEST_DOTFILES/bin/dotfiles-link-grep-shim" "$TEST_DOTFILES/bin/dotfiles-link-perl-shim" "$TEST_DOTFILES/bin/dotfiles-link-sed-shim" "$TEST_DOTFILES/bin/dotfiles-link-awk-shim" "$TEST_DOTFILES/bin/dotfiles-link-git-shim"
  mkdir -p "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin"
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl" >/dev/null 2>&1 || true
  mkdir -p "$TEST_DOTFILES/stubs/opt/homebrew/bin"
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" >/dev/null 2>&1 || true
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep" >/dev/null 2>&1 || true
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl" >/dev/null 2>&1 || true
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/bin/gsed"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/gsed"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/gsed" >/dev/null 2>&1 || true
  cp /bin/echo "$TEST_DOTFILES/stubs/opt/homebrew/bin/gawk"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/gawk"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/gawk" >/dev/null 2>&1 || true
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-curl-shim"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-jq-shim"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-grep-shim"
  _rg="/usr/bin/find"; [ -x /opt/homebrew/bin/gfind ] && _rg=/opt/homebrew/bin/gfind
  cp "$_rg" "$TEST_DOTFILES/stubs/opt/homebrew/bin/gfind"
  chmod +x "$TEST_DOTFILES/stubs/opt/homebrew/bin/gfind"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/gfind" >/dev/null 2>&1 || true
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-perl-shim"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-find-shim"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-sed-shim"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-awk-shim"
  cat > "$TEST_DOTFILES/bin/git" <<'EOF'
#!/bin/bash
true
EOF
  chmod +x "$TEST_DOTFILES/bin/git"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-git-shim"
  mkdir -p "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin"
  cp /bin/echo "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13"
  chmod +x "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13"
  codesign --sign - --force "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13" >/dev/null 2>&1 || true
  DOTFILES_UV_PYTHON="$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13" \
    "$TEST_DOTFILES/bin/dotfiles-link-python-shim"

  export DOTFILES_DIR="$TEST_DOTFILES"
  cat > "$TEST_DIR/fakebin/chezmoi" <<FAKE
#!/bin/bash
[ "\${1:-}" = "source-path" ] && printf '%s\n' "$TEST_DOTFILES"
[ "\${1:-}" = "execute-template" ] && echo "false false false full true"
FAKE
  chmod +x "$TEST_DIR/fakebin/chezmoi"
  # Keep /usr/bin/grep ahead of dotfiles shims so doctor.sh uses real grep.
  export PATH="$TEST_DIR/fakebin:$TEST_HOME/.local/bin:${PATH:-}"

  # Doctor framework state
  pass_count=0
  fail_count=0
  warn_count=0
  warn_messages=()
  failed_ids=()

  pass()       { pass_count=$((pass_count + 1)); }
  fail()       { fail_count=$((fail_count + 1)); }
  audit_warn() {
    warn_count=$((warn_count + 1))
    warn_messages+=("$1 ${2:-}")
  }

  # Provide check()/check_advisory() stubs matching dotfiles-doctor signatures
  failed_ids_contains() {
    local want="$1" id
    for id in "${failed_ids[@]:-}"; do
      [ "$id" = "$want" ] && return 0
    done
    return 1
  }

  secret_scan_failures() {
    local id
    for id in "${failed_ids[@]:-}"; do
      case "$id" in
        security.secret_in_file.*|security.no_secrets) return 0 ;;
      esac
    done
    return 1
  }

  check() {
    local id="$1" desc="$2" test_cmd="$3"
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    else
      fail "$desc"
      failed_ids+=("$id")
    fi
  }

  check_advisory() {
    local id="$1" desc="$2" test_cmd="$3" remediation="${4:-}"
    if eval "$test_cmd" >/dev/null 2>&1; then
      pass "$desc"
    else
      audit_warn "$desc" "$remediation"
    fi
  }

  # Initialize a git repo in the dotfiles dir so git ls-files works
  git -C "$TEST_DOTFILES" init -q
  # Use isolated git config with user identity
  export GIT_CONFIG_GLOBAL="$TEST_DIR/gitconfig"
  touch "$GIT_CONFIG_GLOBAL"
  git config --global user.name "Test User"
  git config --global user.email "test@example.com"

  # Mock fd directly so the SSH key scan tests the supported scanner.
  fd() {
    local dir="." candidate
    while [ $# -gt 0 ]; do
      case "$1" in
        -t|--type|-d|--max-depth) shift ;;
        .) ;;
        *) dir="$1" ;;
      esac
      shift || break
    done
    for candidate in "$dir"/*; do
      [ -f "$candidate" ] && printf '%s\n' "$candidate"
    done
  }
  export -f fd 2>/dev/null || true

  # Doctor reads real launchctl PATH; in isolated TEST_HOME that would not include
  # TEST_DOTFILES/bin and falsely fails security.launchctl_path_dotfiles_first.
  launchctl() {
    case "${1:-}" in
      getenv)
        if [ "${2:-}" = PATH ]; then
          printf '%s\n' "$TEST_DOTFILES/bin:/usr/local/bin:/usr/bin:/bin"
        fi
        ;;
    esac
  }
  export -f launchctl 2>/dev/null || true

  command() {
    if [ "${1:-}" = "-v" ]; then
      case "${2:-}" in
        brew) return 1 ;;
        ggrep)
          if [ -n "${PATH:-}" ] && [[ ":$PATH:" != *":$TEST_DOTFILES/bin:"* ]]; then
            [ -x "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep" ] \
              && printf '%s\n' "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep" && return 0
          fi
          [ -x "$TEST_DOTFILES/bin/ggrep" ] && printf '%s\n' "$TEST_DOTFILES/bin/ggrep" && return 0
          ;;
        grep)
          if [ -n "${PATH:-}" ] && [[ ":$PATH:" != *":$TEST_DOTFILES/bin:"* ]]; then
            [ -x /usr/bin/grep ] && printf '%s\n' /usr/bin/grep && return 0
          fi
          [ -x "$TEST_DOTFILES/bin/grep" ] && printf '%s\n' "$TEST_DOTFILES/bin/grep" && return 0
          ;;
        jq)
          if [ -n "${PATH:-}" ] && [[ ":$PATH:" != *":$TEST_DOTFILES/bin:"* ]]; then
            [ -x "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" ] \
              && printf '%s\n' "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" && return 0
          fi
          [ -x "$TEST_DOTFILES/bin/jq" ] && printf '%s\n' "$TEST_DOTFILES/bin/jq" && return 0
          ;;
        python3)
          [ -x "$TEST_DOTFILES/bin/python3" ] && printf '%s\n' "$TEST_DOTFILES/bin/python3" && return 0
          ;;
        python3.13)
          [ -x "$TEST_DOTFILES/bin/python3.13" ] && printf '%s\n' "$TEST_DOTFILES/bin/python3.13" && return 0
          ;;
        perl)
          if [ -n "${PATH:-}" ] && [[ ":$PATH:" != *":$TEST_DOTFILES/bin:"* ]]; then
            [ -x "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl" ] \
              && printf '%s\n' "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl" && return 0
          fi
          [ -x "$TEST_DOTFILES/bin/perl" ] && printf '%s\n' "$TEST_DOTFILES/bin/perl" && return 0
          ;;
        curl)
          if [ -n "${PATH:-}" ] && [[ ":$PATH:" != *":$TEST_DOTFILES/bin:"* ]]; then
            if echo "$PATH" | tr ':' '\n' | grep -q 'opt/curl/bin'; then
              [ -x "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl" ] \
                && printf '%s\n' "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl" && return 0
            fi
            [ -x /usr/bin/curl ] && printf '%s\n' /usr/bin/curl && return 0
          fi
          [ -x "$TEST_DOTFILES/bin/curl" ] && printf '%s\n' "$TEST_DOTFILES/bin/curl" && return 0
          ;;
      esac
    fi
    builtin command "$@"
  }
}

teardown() {
  rm -rf "$TEST_DIR"
}

# The setup mock pins `command -v jq` to $TEST_DOTFILES/bin; tests that model a
# separate applied checkout need the real PATH lookup for jq.
use_real_jq_lookup() {
  eval "_setup_$(declare -f command)"
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "jq" ]; then
      builtin command -v jq
      return
    fi
    _setup_command "$@"
  }
}

install_launchagent_path_repair() {
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
}

write_path_repair_plist() {
  local label="$1"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/$label.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>$TEST_HOME/apps/dotfiles/bin:/usr/bin:/bin</string></dict>
</dict></plist>
EOF
}

write_launchctl_reload_stub() {
  mkdir -p "$TEST_DIR/stub-bin"
  cat > "$TEST_DIR/stub-bin/launchctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$LAUNCHCTL_LOG"
if [ "${1:-}" = "print" ]; then
  if [ "${LAUNCHCTL_CREATE_NODE_BLOCK_AFTER_PRINT:-0}" = "1" ]; then
    mkdir -p "$HOME/.local/state/dotfiles"
    : > "$HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  fi
  [ "${LAUNCHCTL_PRINT_LOADED:-0}" = "1" ]
  exit
fi
if [ "${1:-}" = "kickstart" ]; then
  exit "${LAUNCHCTL_KICKSTART_STATUS:-0}"
fi
exit 0
EOF
  chmod +x "$TEST_DIR/stub-bin/launchctl"
}

run_path_repair_with_launchctl_stub() {
  local loaded="$1"
  run bash -c 'unset -f launchctl 2>/dev/null || true; exec "$@"' bash \
    env PATH="$TEST_DIR/stub-bin:$PATH" HOME="$TEST_HOME" \
    LAUNCHCTL_LOG="$TEST_DIR/launchctl.log" LAUNCHCTL_PRINT_LOADED="$loaded" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
}

run_path_repair_with_late_node_block() {
  run bash -c 'unset -f launchctl 2>/dev/null || true; exec "$@"' bash \
    env PATH="$TEST_DIR/stub-bin:$PATH" HOME="$TEST_HOME" \
    LAUNCHCTL_LOG="$TEST_DIR/launchctl.log" LAUNCHCTL_PRINT_LOADED=1 \
    LAUNCHCTL_CREATE_NODE_BLOCK_AFTER_PRINT=1 \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
}

@test "security: ssh directory permissions pass when 700" {
  chmod 700 "$TEST_HOME/.ssh"
  # Create an ssh config with correct permissions
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$pass_count" -ge 1 ]
}

# The Linux CI shim adds -L to BSD mode reads, hiding link mistakes.
use_native_link_modes() {
  if [[ "$OSTYPE" == linux* ]]; then
    stat() {
      if [[ "$1" == -f && "$2" == %Lp ]]; then
        shift 2
        /usr/bin/stat -c %a "$@"
      else
        command stat "$@"
      fi
    }
  fi
}

@test "security: linked SSH config accepts 600 and 644 and warns on 666" {
  use_native_link_modes
  touch "$TEST_HOME/target"
  ln -s "$TEST_HOME/target" "$TEST_HOME/.ssh/config"
  check_advisory() {
    if [ "$1" = security.ssh_config_perms ]; then
      config_check="$3"
    fi
  }
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ -n "${config_check:-}" ]
  chmod 600 "$TEST_HOME/target"
  eval "$config_check"
  chmod 644 "$TEST_HOME/target"
  eval "$config_check"
  chmod 666 "$TEST_HOME/target"
  if eval "$config_check"; then return 1; fi
}

@test "security: linked SSH directory and sensitive file use target permissions" {
  use_native_link_modes
  mv "$TEST_HOME/.ssh" "$TEST_HOME/keys"
  chmod 700 "$TEST_HOME/keys"
  ln -s "$TEST_HOME/keys" "$TEST_HOME/.ssh"
  touch "$TEST_HOME/target"
  chmod 600 "$TEST_HOME/target"
  ln -s "$TEST_HOME/target" "$TEST_HOME/.netrc"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  if failed_ids_contains security.ssh_dir_perms; then return 1; fi
  [[ "${warn_messages[*]}" != *".netrc"* ]]
}

@test "security: ssh directory permissions fail when wrong" {
  chmod 755 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 644 "$TEST_HOME/.ssh/config"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "security: private key permissions pass when 600" {
  chmod 700 "$TEST_HOME/.ssh"
  # Create a fake private key with correct permissions
  cat > "$TEST_HOME/.ssh/id_test" <<'KEY'
-----BEGIN OPENSSH PRIVATE KEY----- # dotfiles-secret-allowlist: bats fixture fake key
fake-key-data-for-testing
-----END OPENSSH PRIVATE KEY-----
KEY
  chmod 600 "$TEST_HOME/.ssh/id_test"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  # ssh dir + private key + config perms + forwarding + secrets + .env + git safety
  [ "$pass_count" -ge 3 ]
}

@test "security: private key permissions fail when wrong" {
  chmod 700 "$TEST_HOME/.ssh"
  cat > "$TEST_HOME/.ssh/id_bad" <<'KEY'
-----BEGIN OPENSSH PRIVATE KEY----- # dotfiles-secret-allowlist: bats fixture fake key
fake-key-data-for-testing
-----END OPENSSH PRIVATE KEY-----
KEY
  chmod 644 "$TEST_HOME/.ssh/id_bad"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "security: fd unavailable warns instead of using a fallback scanner" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  unset -f fd
  command() {
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "fd" ]; then return 1; fi
    if [ "${1:-}" = "-v" ] && [ "${2:-}" = "brew" ]; then return 1; fi
    builtin command "$@"
  }

  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"

  [ "$warn_count" -ge 1 ]
}

@test "security: ssh key scan has no shell find fallback" {
  ! /usr/bin/grep -q '||[[:space:]]*find' "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
}

@test "security: no secrets detected in clean tracked files" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  # Create a clean tracked file
  echo "# just a comment" > "$TEST_DOTFILES/clean_file.sh"
  git -C "$TEST_DOTFILES" add clean_file.sh
  git -C "$TEST_DOTFILES" commit -q -m "add clean file" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  # Should pass the secrets check
  [ "$pass_count" -ge 1 ]
}

@test "security: detects secrets in tracked files" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  # Create a file with a secret pattern
  echo 'API_KEY="sk_live_abcdefghijklmnop1234"' > "$TEST_DOTFILES/leaky.sh" # dotfiles-secret-allowlist: writes a fixture that the scanner must catch
  git -C "$TEST_DOTFILES" add leaky.sh
  git -C "$TEST_DOTFILES" commit -q -m "add leaky file" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "security: detects secrets even when the line mentions TODO or example" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  echo 'API_KEY="sk_live_abcdefghijklmnop1234" # TODO rotate this example' > "$TEST_DOTFILES/leaky_example.sh" # dotfiles-secret-allowlist: writes a fixture that the scanner must catch
  git -C "$TEST_DOTFILES" add leaky_example.sh
  git -C "$TEST_DOTFILES" commit -q -m "add leaky example file" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "security: allows structured secret scan comments" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  echo 'API_KEY="sk_live_intentionalfixture" # dotfiles-secret-allowlist: fake credential for scanner coverage' > "$TEST_DOTFILES/allowlisted.sh"
  git -C "$TEST_DOTFILES" add allowlisted.sh
  git -C "$TEST_DOTFILES" commit -q -m "add allowlisted fixture" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! secret_scan_failures
}

@test "security: ignores intentional test secret fixtures" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  mkdir -p "$TEST_DOTFILES/tests"
  echo 'API_KEY="sk_live_intentionaltestfixture"' > "$TEST_DOTFILES/tests/audit_fixture.bats" # dotfiles-secret-allowlist: writes an explicit fixture-path secret
  git -C "$TEST_DOTFILES" add tests/audit_fixture.bats
  git -C "$TEST_DOTFILES" commit -q -m "add test fixture" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! secret_scan_failures || false
  [ "$pass_count" -ge 1 ]
}

@test "security: no .env files tracked passes" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  echo "# readme" > "$TEST_DOTFILES/README.md"
  git -C "$TEST_DOTFILES" add README.md
  git -C "$TEST_DOTFILES" commit -q -m "add readme" --no-gpg-sign
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$pass_count" -ge 1 ]
}

@test "security: sensitive file not world-readable passes" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  # Create a sensitive file with safe permissions
  echo "machine example.com" > "$TEST_HOME/.netrc"
  chmod 600 "$TEST_HOME/.netrc"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$pass_count" -ge 1 ]
}

@test "security: sensitive file world-readable warns" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  # Create a world-readable sensitive file
  echo "machine example.com" > "$TEST_HOME/.netrc"
  chmod 644 "$TEST_HOME/.netrc"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$warn_count" -ge 1 ]
  [[ "${warn_messages[*]}" == *"chmod 600 ~/.netrc"* ]]
}

@test "security: shell secrets warn with a repair for group or other access" {
  touch "$HOME/.zshenv.secrets" "$HOME/.zshrc.local"
  chmod 644 "$HOME/.zshenv.secrets"
  chmod 640 "$HOME/.zshrc.local"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [[ "${warn_messages[*]}" == *"chmod 600 ~/.zshenv.secrets"* ]]
  [[ "${warn_messages[*]}" == *"chmod 600 ~/.zshrc.local"* ]]
}

@test "security: shell secrets at mode 600 need no repair" {
  touch "$HOME/.zshenv.secrets" "$HOME/.zshrc.local"
  chmod 600 "$HOME/.zshenv.secrets" "$HOME/.zshrc.local"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [[ "${warn_messages[*]}" != *".zshenv.secrets"* ]]
  [[ "${warn_messages[*]}" != *".zshrc.local"* ]]
}

@test "security: git credential store warns" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"
  git config --global credential.helper store
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$warn_count" -ge 1 ]
  [[ "${warn_messages[*]}" == *"git config --global --unset credential.helper"* ]]
}

@test "security: unsigned commits warning explains git config path" {
  chmod 700 "$TEST_HOME/.ssh"
  echo "Host *" > "$TEST_HOME/.ssh/config"
  chmod 600 "$TEST_HOME/.ssh/config"

  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"

  [ "$warn_count" -ge 1 ]
  [[ "${warn_messages[*]}" == *"git config --global commit.gpgsign true"* ]]
  [[ "${warn_messages[*]}" == *"skip only if your team does not require signed commits"* ]]
}

@test "security: ssh agent forwarding global warns" {
  chmod 700 "$TEST_HOME/.ssh"
  cat > "$TEST_HOME/.ssh/config" <<'SSH'
Host *
  ForwardAgent yes
  ServerAliveInterval 60
SSH
  chmod 600 "$TEST_HOME/.ssh/config"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$warn_count" -ge 1 ]
}

# ── pipx venv architecture drift (arm64 host, x86_64 venv) ─────────────────
# Regression net for the 2026-05-29 dotfiles-upgrade `pipx` failure: all four
# pipx venvs were x86_64 on this arm64 Mac, which broke `pipx upgrade-all`.

@test "security: pipx venv on x86_64 python (arm64 host) is flagged as arch drift" {
  [ "$(uname -m)" = "arm64" ] || skip "pipx arch-drift check only fires on arm64 hosts"
  mkdir -p "$TEST_HOME/.local/pipx/venvs/badpkg"
  cat > "$TEST_HOME/.local/pipx/venvs/badpkg/pyvenv.cfg" <<'CFG'
home = /Users/x/.local/share/uv/python/cpython-3.13.13-macos-x86_64-none/bin
include-system-site-packages = false
version = 3.13.13
executable = /Users/x/.local/share/uv/python/cpython-3.13.13-macos-x86_64-none/bin/python3.13
CFG
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.pipx_venv_native_arch.badpkg"
}

@test "security: pipx venv on native arm64 python is NOT flagged" {
  [ "$(uname -m)" = "arm64" ] || skip "pipx arch-drift check only fires on arm64 hosts"
  mkdir -p "$TEST_HOME/.local/pipx/venvs/goodpkg"
  cat > "$TEST_HOME/.local/pipx/venvs/goodpkg/pyvenv.cfg" <<'CFG'
home = /Users/x/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin
include-system-site-packages = false
version = 3.13.13
executable = /Users/x/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13
CFG
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.pipx_venv_native_arch.goodpkg"
}

@test "security: env shebang in bin/ is flagged" {
  mkdir -p "$TEST_DOTFILES/bin"
  cat > "$TEST_DOTFILES/bin/bad-script" <<'EOF'
#!/usr/bin/env bash
echo bad
EOF
  chmod +x "$TEST_DOTFILES/bin/bad-script"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.no_env_shebang.bin_bad-script"
}

@test "security: clean bin/ passes no_env_shebangs check" {
  mkdir -p "$TEST_DOTFILES/bin"
  cat > "$TEST_DOTFILES/bin/good-script" <<'EOF'
#!/bin/bash
echo ok
EOF
  chmod +x "$TEST_DOTFILES/bin/good-script"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -q '^security\.no_env_shebang'
}

@test "security: env shebang in git-hooks/ is flagged" {
  mkdir -p "$TEST_DOTFILES/git-hooks"
  cat > "$TEST_DOTFILES/git-hooks/pre-commit" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$TEST_DOTFILES/git-hooks/pre-commit"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.no_env_shebang.git-hooks_pre-commit"
}

@test "security: LaunchAgent plist with /usr/bin/env is flagged" {
  mkdir -p "$TEST_DOTFILES/launchagents"
  cat > "$TEST_DOTFILES/launchagents/com.dotfiles.bad.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/env</string>
    <string>bash</string>
    <string>/tmp/run.sh</string>
  </array>
</dict></plist>
EOF
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.launchagent_no_env.launchagents_com.dotfiles.bad.plist"
}

@test "security: unsigned endpoint shim is flagged" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  _find_target="$(readlink "$TEST_DOTFILES/bin/find" 2>/dev/null || true)"
  if [ -n "$_find_target" ] && [ "${_find_target#/}" = "$_find_target" ]; then
    _find_target="$TEST_DOTFILES/bin/$_find_target"
  else
    _find_target="$TEST_DOTFILES/bin/find"
  fi
  codesign --remove-signature "$_find_target" >/dev/null 2>&1 || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  printf '%s\n' "${failed_ids[@]:-}" | /usr/bin/grep -qx "security.endpoint_shims_adhoc_signed"
}

check_with_shims_on_path() {
  # The command -v stub needs the shim directory. Keep real grep ahead of it.
  local PATH="$PATH:$TEST_DOTFILES/bin"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
}

@test "security: curl shim exists as symlink" {
  check_with_shims_on_path
  ! failed_ids_contains "security.curl_shim" || false
  ! failed_ids_contains "security.curl_shim_not_script" || false
  ! failed_ids_contains "security.curl_not_system" || false
  ! failed_ids_contains "security.curl_not_bare_homebrew" || false
  ! failed_ids_contains "security.curl_launchagent_path" || false
  ! failed_ids_contains "security.curl_launchagent_not_system" || false
  ! failed_ids_contains "security.brew_curl_adhoc_signed"
}

@test "security: jq shim exists as symlink" {
  check_with_shims_on_path
  ! failed_ids_contains "security.jq_shim" || false
  ! failed_ids_contains "security.jq_shim_not_script" || false
  ! failed_ids_contains "security.jq_not_system" || false
  ! failed_ids_contains "security.jq_not_bare_homebrew" || false
  ! failed_ids_contains "security.jq_launchagent_path" || false
  ! failed_ids_contains "security.deployed_la_jq"
}

@test "security: jq bash script shim is auto-fixed by doctor" {
  rm -f "$TEST_DOTFILES/bin/jq"
  cat >"$TEST_DOTFILES/bin/jq" <<'EOF'
#!/bin/bash
exec /opt/homebrew/bin/jq "$@"
EOF
  chmod +x "$TEST_DOTFILES/bin/jq"
  [ ! -L "$TEST_DOTFILES/bin/jq" ]
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.jq_shim_not_script"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-jq-shim"
  [ -L "$TEST_DOTFILES/bin/jq" ]
}

@test "security: unsigned uv python is flagged" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  mkdir -p "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin"
  cp /bin/echo "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13"
  codesign --remove-signature "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13" 2>/dev/null || true
  chmod +x "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.uv_python_adhoc_signed"
}

# A check that can never pass must not be a red failure (#1505).
@test "security: system tools on the Homebrew-only PATH warn and never fail" {
  # A PATH with no Homebrew, so every tool resolves to the system one.
  # Bash rewrites the module: `sed` on this PATH is one of the fixture stubs.
  local src old='_sandbox_hb_path="/opt/homebrew/bin:/usr/bin:/bin"' new='_sandbox_hb_path="/usr/bin:/bin"'
  local old_dir='-d /opt/homebrew/bin ]' new_dir='-d / ]'
  src="$(< "$BATS_TEST_DIRNAME/../modules/security/doctor.sh")"
  src="${src//"$old"/$new}"
  src="${src//"$old_dir"/$new_dir}"
  [[ "$src" == *"$new"* ]]
  printf '%s\n' "$src" > "$TEST_DIR/security-doctor.sh"
  printf '#!/bin/bash\nexit 0\n' > "$TEST_DIR/fakebin/codesign"
  chmod +x "$TEST_DIR/fakebin/codesign"
  ln -sfn /bin/echo "$TEST_DOTFILES/bin/python3"
  # setup() fakes `command -v python3`; this test needs the real lookup.
  unset -f command
  source "$TEST_DIR/security-doctor.sh"
  [[ "${warn_messages[*]}" == *"hits /usr/bin/python3"* ]]
  for tool in sed awk python3 find grep; do
    if failed_ids_contains "security.sandbox_homebrew_only_${tool}_system"; then return 1; fi
  done
}

@test "security: python3 shims exist" {
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! failed_ids_contains "security.python3_shim" || false
  ! failed_ids_contains "security.python3_13_shim" || false
  ! failed_ids_contains "security.python3_shim_not_script" || false
  ! failed_ids_contains "security.python3_13_shim_not_script"
}

@test "security: grep and ggrep shims exist as symlinks" {
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! failed_ids_contains "security.grep_shim" || false
  ! failed_ids_contains "security.ggrep_shim" || false
  ! failed_ids_contains "security.grep_shim_not_script" || false
  ! failed_ids_contains "security.ggrep_shim_not_script" || false
  ! failed_ids_contains "security.ggrep_launchagent_path" || false
  ! failed_ids_contains "security.grep_launchagent_path"
}

@test "security: homebrew-only sandbox PATH flags bare ggrep when unsigned" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  codesign --remove-signature "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep" 2>/dev/null || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.sandbox_ggrep_signed"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/ggrep" >/dev/null 2>&1 || true
}

@test "security: homebrew-only sandbox PATH flags bare perl when unsigned" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  codesign --remove-signature "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl" 2>/dev/null || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.sandbox_perl_signed"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/perl" >/dev/null 2>&1 || true
}

@test "security: homebrew-only sandbox PATH flags bare jq when unsigned" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  codesign --remove-signature "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" 2>/dev/null || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.sandbox_jq_signed"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" >/dev/null 2>&1 || true
}

@test "security: keg curl PATH without dotfiles/bin flags bare curl when unsigned" {
  [[ "$OSTYPE" == darwin* ]] || skip "requires Mach-O binaries and Apple codesign"
  codesign --remove-signature "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl" 2>/dev/null || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.sandbox_curl_signed"
  codesign --sign - --force "$TEST_DOTFILES/stubs/opt/homebrew/opt/curl/bin/curl" >/dev/null 2>&1 || true
}

@test "security: grep bash script shim is auto-fixed by doctor" {
  rm -f "$TEST_DOTFILES/bin/grep" "$TEST_DOTFILES/bin/ggrep"
  cat >"$TEST_DOTFILES/bin/grep" <<'EOF'
#!/bin/bash
exec /opt/homebrew/bin/ggrep "$@"
EOF
  chmod +x "$TEST_DOTFILES/bin/grep"
  [ ! -L "$TEST_DOTFILES/bin/grep" ]
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.grep_shim_not_script"
  DOTFILES_BREW_PREFIX="$TEST_DOTFILES/stubs/opt/homebrew" "$TEST_DOTFILES/bin/dotfiles-link-grep-shim"
  [ -L "$TEST_DOTFILES/bin/grep" ]
  [ -L "$TEST_DOTFILES/bin/ggrep" ]
}

@test "security: deployed agentbrew LaunchAgent without dotfiles/bin fails ggrep PATH check" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.agentbrew.competitor-watch.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.agentbrew.competitor-watch</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_DOTFILES/stubs/opt/homebrew/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.deployed_la_ggrep.com.agentbrew.competitor-watch"
  failed_ids_contains "security.deployed_la_curl.com.agentbrew.competitor-watch"
  failed_ids_contains "security.deployed_la_perl.com.agentbrew.competitor-watch"
}

@test "security: deployed example worker without dotfiles/bin fails jq PATH check" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.example.worker.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.example.worker</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_DOTFILES/stubs/opt/homebrew/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.deployed_la_jq.com.example.worker"
}

@test "security: deployed watchman LaunchAgent with stale dotfiles path fails jq PATH check" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.github.facebook.watchman</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_HOME/apps/dotfiles/bin:/usr/local/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.deployed_la_jq.com.github.facebook.watchman"
  failed_ids_contains "security.deployed_la_stale_dotfiles_path.com.github.facebook.watchman"
}

@test "security: endpoint-path repair skips an empty-dict stub plist quietly" {
  # Vendor updaters (Keystone, Dropbox) leave valid XML stubs with no keys.
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.google.keystone.agent.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict/>
</plist>
EOF
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 0
  [ "$status" -eq 0 ]
  [[ "$output" != *"⚠"* ]] || { echo "unexpected warning: $output"; false; }
  [[ "$output" != *"not XML"* ]]
}

@test "security: endpoint-path repair still warns on a malformed plist" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  printf '%s\n' '<?xml version="1.0"?><plist><dict><key>Label' \
    > "$TEST_HOME/Library/LaunchAgents/com.example.broken.plist"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"⚠ Skipping invalid LaunchAgent plist (plutil -lint failed): com.example.broken.plist"* ]]
}

@test "security: dotfiles-fix-launchagent-endpoint-path repairs watchman stale PATH" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.github.facebook.watchman</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_HOME/apps/dotfiles/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  HOME="$TEST_HOME" DOTFILES_DIR="$TEST_DOTFILES" "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  path="$(/usr/libexec/PlistBuddy -c 'Print :EnvironmentVariables:PATH' \
    "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist")"
  canon_bin="$(cd "$TEST_DOTFILES/bin" && pwd -P)"
  [[ "$path" == "${canon_bin}:"* ]] \
    || { echo "expected PATH to begin with $canon_bin, got $path"; false; }
  ! [[ "$path" == *"apps/dotfiles/bin"* ]]
}

@test "security: dotfiles-fix-launchagent-endpoint-path drops a dev checkout bin ahead of DOTFILES_DIR" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_DIR/stub-bin"
  canon_bin="$(cd "$TEST_DOTFILES/bin" && pwd -P)"
  printf '#!/bin/bash\necho "$*" >> "%s/launchctl.log"\n' "$TEST_DIR" > "$TEST_DIR/stub-bin/launchctl"
  chmod +x "$TEST_DIR/stub-bin/launchctl"
  cat > "$TEST_HOME/Library/LaunchAgents/com.example.dev-bin-test.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.example.dev-bin-test</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_HOME/apps/tooling/dotfiles/bin:$canon_bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  PATH="$TEST_DIR/stub-bin:$PATH" HOME="$TEST_HOME" DOTFILES_DIR="$TEST_DOTFILES" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  path="$(/usr/libexec/PlistBuddy -c 'Print :EnvironmentVariables:PATH' \
    "$TEST_HOME/Library/LaunchAgents/com.example.dev-bin-test.plist")"
  [ "$path" = "${canon_bin}:/usr/bin:/bin" ] \
    || { echo "expected $canon_bin:/usr/bin:/bin, got $path"; false; }
}

@test "security: LaunchAgent PATH repair does not reload an unloaded job" {
  write_path_repair_plist "com.example.unloaded"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"job was not reloaded"* ]]
  /usr/bin/grep -q '^print gui/' "$TEST_DIR/launchctl.log"
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load)' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair reloads only a job loaded before repair" {
  write_path_repair_plist "com.example.loaded"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"Fixed and reloaded PATH"* ]]
  /usr/bin/grep -q '^print gui/' "$TEST_DIR/launchctl.log"
  /usr/bin/grep -q '^bootout gui/' "$TEST_DIR/launchctl.log"
  /usr/bin/grep -q '^bootstrap gui/' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair does not restart a retired job" {
  write_path_repair_plist "com.dotfiles.claude-remote-control"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"reload skipped by current safety policy"* ]]
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load)' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair fails without reloading a gated job when chezmoi config is unreadable" {
  write_path_repair_plist "com.dotfiles.dotfiles-sync"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  cat > "$TEST_DIR/fakebin/chezmoi" <<FAKE
#!/bin/bash
[ "\${1:-}" = "source-path" ] && printf '%s\n' "$TEST_DOTFILES"
[ "\${1:-}" = "execute-template" ] && { echo "chezmoi: invalid config" >&2; exit 1; }
FAKE
  chmod +x "$TEST_DIR/fakebin/chezmoi"
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 1 ]
  [[ "$output" == *"Could not read chezmoi schedule settings"* ]]
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load)' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair never loads blocked Node jobs" {
  write_path_repair_plist "com.agentbrew.competitor-watch"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  mkdir -p "$TEST_HOME/.local/state/dotfiles"
  : > "$TEST_HOME/.local/state/dotfiles/endpoint-node-publisher-blocked"
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"reload skipped by current safety policy"* ]]
  /usr/bin/grep -q '^print gui/' "$TEST_DIR/launchctl.log"
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load)' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair rechecks safe mode before reloading a Node job" {
  write_path_repair_plist "com.agentbrew.competitor-watch"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_late_node_block
  [ "$status" -eq 0 ]
  [[ "$output" == *"reload skipped by current safety policy"* ]]
  /usr/bin/grep -q '^print gui/' "$TEST_DIR/launchctl.log"
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load)' "$TEST_DIR/launchctl.log"
}

@test "security: LaunchAgent PATH repair with no usable checkout is report-only" {
  local label=com.dotfiles.dotfiles-sync
  write_path_repair_plist "$label"
  install_launchagent_path_repair
  write_launchctl_reload_stub
  cp "$HOME/Library/LaunchAgents/$label.plist" "$TEST_DIR/before.plist"
  printf '#!/bin/bash\nexit 127\n' > "$TEST_DIR/fakebin/chezmoi"
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"report-only outside the applied checkout"* ]]
  [ ! -e "$TEST_DIR/launchctl.log" ]
  cmp "$TEST_DIR/before.plist" "$HOME/Library/LaunchAgents/$label.plist"
}

@test "security: LaunchAgent PATH repair from a dev checkout is report-only" {
  setup_distinct_dotfiles_checkouts "$TEST_DOTFILES" "$TEST_DIR/applied"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_DIR/stub-bin" "$TEST_APPLIED_DOTFILES/bin"
  applied_bin="$(cd "$TEST_APPLIED_DOTFILES" && pwd)/bin"
  dev_bin="$(cd "$TEST_DOTFILES/bin" && pwd -P)"
  printf '#!/bin/bash\necho "$*" >> "%s/launchctl.log"\n' "$TEST_DIR" > "$TEST_DIR/stub-bin/launchctl"
  cat > "$TEST_DIR/stub-bin/chezmoi" <<FAKE
#!/bin/bash
[ "\$1" = "source-path" ] && printf '%s\n' "$TEST_DIR/applied"
[ "\$1" = "execute-template" ] && echo "false false false full true"
FAKE
  chmod +x "$TEST_DIR/stub-bin/launchctl" "$TEST_DIR/stub-bin/chezmoi"
  cat > "$TEST_HOME/Library/LaunchAgents/com.example.applied-bin-test.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.example.applied-bin-test</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$dev_bin:$applied_bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  cp "$BATS_TEST_DIRNAME/../lib/launchctl-timeout.sh" "$TEST_DOTFILES/lib/launchctl-timeout.sh"
  cp "$BATS_TEST_DIRNAME/../lib/dotfiles-source-dir.sh" "$TEST_DOTFILES/lib/dotfiles-source-dir.sh"
  cp "$BATS_TEST_DIRNAME/../bin/dotfiles-fix-launchagent-endpoint-path" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  chmod +x "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  run env PATH="$TEST_DIR/stub-bin:$PATH" HOME="$TEST_HOME" DOTFILES_DIR="$TEST_DOTFILES" \
    "$TEST_DOTFILES/bin/dotfiles-fix-launchagent-endpoint-path"
  [ "$status" -eq 0 ]
  [[ "$output" == *"report-only outside the applied checkout"* ]]
  plist="$TEST_HOME/Library/LaunchAgents/com.example.applied-bin-test.plist"
  path="$(/usr/libexec/PlistBuddy -c 'Print :EnvironmentVariables:PATH' "$plist")"
  [ "$path" = "${dev_bin}:${applied_bin}:/usr/bin:/bin" ]
  [ ! -s "$TEST_DIR/launchctl.log" ]
}

@test "security: deployed LaunchAgent PATH is checked against DOTFILES_LINK_DIR bin" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_DIR/applied/bin"
  printf '#!/bin/bash\n' > "$TEST_DIR/applied/bin/jq"
  chmod +x "$TEST_DIR/applied/bin/jq"
  cat > "$TEST_HOME/Library/LaunchAgents/com.example.link-dir-test.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.example.link-dir-test</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_DIR/applied/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  DOTFILES_LINK_DIR="$TEST_DIR/applied"
  use_real_jq_lookup
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$DOTFILES_DIR" = "$TEST_DOTFILES" ]
  ! failed_ids_contains "security.deployed_la_jq.com.example.link-dir-test"
}

@test "security: memory daemon keeps its isolated uvx PATH" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.agentbrew.mcp-memory.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.agentbrew.mcp-memory</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! failed_ids_contains "security.deployed_la_jq.com.agentbrew.mcp-memory" || false
  ! failed_ids_contains "security.deployed_la_ggrep.com.agentbrew.mcp-memory" || false
  ! failed_ids_contains "security.deployed_la_curl.com.agentbrew.mcp-memory" || false
  ! failed_ids_contains "security.deployed_la_perl.com.agentbrew.mcp-memory"
}

@test "security: deployed LaunchAgent PATH with a dev checkout bin ahead of DOTFILES_LINK_DIR fails" {
  chmod 700 "$TEST_HOME/.ssh"
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_DIR/applied/bin" "$TEST_DIR/dev/bin"
  printf '#!/bin/bash\n' > "$TEST_DIR/applied/bin/jq"
  printf '#!/bin/bash\n' > "$TEST_DIR/dev/bin/jq"
  chmod +x "$TEST_DIR/applied/bin/jq" "$TEST_DIR/dev/bin/jq"
  cat > "$TEST_HOME/Library/LaunchAgents/com.example.dev-link-test.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.example.dev-link-test</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_DIR/dev/bin:$TEST_DIR/applied/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  DOTFILES_LINK_DIR="$TEST_DIR/applied"
  use_real_jq_lookup
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.deployed_la_jq.com.example.dev-link-test"
}

@test "security: launchctl PATH with the DOTFILES_LINK_DIR bin first passes" {
  mkdir -p "$TEST_DIR/applied/bin"
  launchctl() {
    [ "${1:-}" = getenv ] && [ "${2:-}" = PATH ] \
      && printf '%s\n' "$TEST_DIR/applied/bin:/usr/bin:/bin"
    return 0
  }
  DOTFILES_LINK_DIR="$TEST_DIR/applied"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! failed_ids_contains "security.launchctl_path_dotfiles_first"
}

@test "security: launchctl PATH without any dotfiles bin still fails" {
  mkdir -p "$TEST_DIR/applied/bin"
  launchctl() {
    [ "${1:-}" = getenv ] && [ "${2:-}" = PATH ] \
      && printf '%s\n' "/usr/bin:/bin:$TEST_DIR/applied/bin"
    return 0
  }
  DOTFILES_LINK_DIR="$TEST_DIR/applied"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  failed_ids_contains "security.launchctl_path_dotfiles_first"
}

@test "security: fix-launchagent unloads a loaded watchman job when its Program binary is missing" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_HOME/bin"
  cat > "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.github.facebook.watchman</string>
  <key>ProgramArguments</key>
  <array>
    <string>$TEST_HOME/missing-watchman</string>
    <string>--foreground</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$TEST_HOME/apps/dotfiles/bin:/usr/bin:/bin</string>
  </dict>
</dict>
</plist>
EOF
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"unloading orphan LaunchAgent"* ]]
  [[ "$output" != *"Kickstarted com.github.facebook.watchman"* ]]
  /usr/bin/grep -q '^bootout gui/' "$TEST_DIR/launchctl.log"
}

@test "security: fix-launchagent reports the watchman path on kickstart timeout" {
  local program="$TEST_HOME/watchman stub"
  ln -s /bin/echo "$program"
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>Label</key><string>com.github.facebook.watchman</string>
  <key>ProgramArguments</key><array><string>$program</string></array>
</dict></plist>
EOF
  install_launchagent_path_repair
  write_launchctl_reload_stub
  LAUNCHCTL_KICKSTART_STATUS=124 run_path_repair_with_launchctl_stub 1
  [ "$status" -eq 0 ]
  [[ "$output" == *"watchman kickstart did not complete — apply continues (check $program)"* ]]
  [[ "$output" != *"command not found"* ]]
}

@test "security: fix-launchagent does not start an unloaded watchman job" {
  mkdir -p "$TEST_HOME/Library/LaunchAgents" "$TEST_HOME/bin"
  cat > "$TEST_HOME/Library/LaunchAgents/com.github.facebook.watchman.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.github.facebook.watchman</string>
  <key>ProgramArguments</key>
  <array><string>/bin/echo</string><string>watchman</string></array>
  <key>EnvironmentVariables</key>
  <dict><key>PATH</key><string>$TEST_HOME/apps/dotfiles/bin:/usr/bin:/bin</string></dict>
</dict>
</plist>
EOF
  install_launchagent_path_repair
  write_launchctl_reload_stub
  run_path_repair_with_launchctl_stub 0
  [ "$status" -eq 0 ]
  [[ "$output" == *"job was not reloaded"* ]]
  /usr/bin/grep -q '^print gui/' "$TEST_DIR/launchctl.log"
  ! /usr/bin/grep -qE '^(bootout|unload|bootstrap|load|kickstart)' "$TEST_DIR/launchctl.log"
}

@test "security: perl shim exists as symlink" {
  check_with_shims_on_path
  ! failed_ids_contains "security.perl_shim" || false
  ! failed_ids_contains "security.perl_shim_not_script" || false
  ! failed_ids_contains "security.perl_not_system" || false
  ! failed_ids_contains "security.perl_not_bare_homebrew" || false
  ! failed_ids_contains "security.perl_launchagent_path" || false
  ! failed_ids_contains "security.brew_perl_adhoc_signed"
}

@test "security: python3 under LaunchAgent PATH is not system python" {
  mkdir -p "$TEST_HOME/.local/bin"
  ln -sf "$TEST_HOME/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13" \
    "$TEST_HOME/.local/bin/python3.13" 2>/dev/null || true
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! failed_ids_contains "security.python3_launchagent_path"
}

# ── security.deployed_la_locale (advisory) ───────────────────────────
_write_la_plist() {  # $1 = label, $2 = extra EnvironmentVariables XML
  mkdir -p "$TEST_HOME/Library/LaunchAgents"
  cat > "$TEST_HOME/Library/LaunchAgents/$1.plist" <<EOF2
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$1</string>
  $2
</dict>
</plist>
EOF2
}

_locale_warning() {
  printf '%s\n' "${warn_messages[@]:-}" | grep -F "Other owners' LaunchAgents that set PATH also set LANG or LC_ALL"
}

@test "security: deployed_la_locale names another owner's agent that sets PATH but no locale" {
  chmod 700 "$TEST_HOME/.ssh"
  _write_la_plist com.example.nolocale "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string></dict>"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  _locale_warning | grep -qF "missing: com.example.nolocale"
}

@test "security: deployed_la_locale ignores agents with LANG or LC_ALL, dotfiles agents, and agents without PATH" {
  chmod 700 "$TEST_HOME/.ssh"
  _write_la_plist com.example.lang "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string><key>LANG</key><string>C.UTF-8</string></dict>"
  _write_la_plist com.example.lcall "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string><key>LC_ALL</key><string>C.UTF-8</string></dict>"
  _write_la_plist com.dotfiles.mine "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string></dict>"
  _write_la_plist com.example.vendor ""
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  ! _locale_warning
}

@test "security: deployed_la_locale warns once and never edits the plist" {
  chmod 700 "$TEST_HOME/.ssh"
  _write_la_plist com.example.a "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string></dict>"
  _write_la_plist com.example.b "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/usr/bin:/bin</string></dict>"
  local before
  before="$(cat "$TEST_HOME/Library/LaunchAgents/com.example.a.plist")"
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$(_locale_warning | wc -l | tr -d ' ')" -eq 1 ]
  _locale_warning | grep -qF "com.example.a com.example.b"
  [ "$before" = "$(cat "$TEST_HOME/Library/LaunchAgents/com.example.a.plist")" ]
}

@test "security: agent_config_backup_bearer repair runs in a child bash process" {
  chmod 700 "$TEST_HOME/.ssh"
  printf '{"token":"Bearer %s"}' "$(printf 'x%.0s' $(seq 1 32))" > "$TEST_HOME/.claude.json.bak"
  load doctor-fix
  load_doctor_fix
  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    [ "$id" = "security.agent_config_backup_bearer" ] || return 0
    if eval "$test_cmd" >/dev/null 2>&1; then return 0; fi
    [ -n "$fix_cmd" ] || return 1
    _fix "$id" "$fix_cmd" "$test_cmd"
  }
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ "$(cat "$TEST_DIR/fixed")" = security.agent_config_backup_bearer ]
  grep -q 'Bearer REDACTED' "$TEST_HOME/.claude.json.bak"
  ! grep -q "$(printf 'x%.0s' $(seq 1 32))" "$TEST_HOME/.claude.json.bak"
}

@test "setup links the jq shim into the test HOME, never the real one" {
  # Regression: setup ran dotfiles-link-jq-shim before it set HOME, so the
  # real ~/.local/bin/jq became an echo stub and broke jq in later suites.
  [ "$(readlink "$TEST_HOME/.local/bin/jq")" = "$TEST_DOTFILES/stubs/opt/homebrew/bin/jq" ]
}

@test "security: global agent forwarding is found before the first Host and in any case" {
  echo "Host example" > "$TEST_HOME/.ssh/config"
  local forwarding_test=""
  check_advisory() {
    [ "$1" != security.ssh_agent_forwarding ] || forwarding_test="$3"
  }
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ -n "$forwarding_test" ]
  local config
  for config in \
    'ForwardAgent yes\nHost example\n' \
    'forwardagent=yes\n' \
    'Host *\n  forwardagent YES\n' \
    'Host example\n  User a\nHost *\n  ForwardAgent yes\n' \
    'Match all\n\tForwardAgent yes\n'; do
    printf "$config" > "$TEST_HOME/.ssh/config"
    if eval "$forwarding_test"; then echo "missed: $config"; return 1; fi
  done
  for config in \
    'Host example\n  ForwardAgent yes\n' \
    '# ForwardAgent yes\nForwardAgent no\n' \
    'Host *\n  ForwardAgent no\nHost example\n  ForwardAgent yes\n'; do
    printf "$config" > "$TEST_HOME/.ssh/config"
    if ! eval "$forwarding_test"; then echo "false alarm: $config"; return 1; fi
  done
}

# The layout of private_dot_ssh/private_config.tmpl. OpenSSH resolves `~` in an
# Include against the account home, not $HOME, so the paths are absolute here.
_managed_ssh_layout() {
  printf 'Include "%s/.ssh/config.enterprise*"\nInclude "%s/.ssh/config.local"\nHost *\n  UseKeychain yes\n' \
    "$TEST_HOME" "$TEST_HOME" > "$TEST_HOME/.ssh/config"
}

@test "security: agent forwarding in an included SSH file is found" {
  _managed_ssh_layout
  printf 'Host *\n  ForwardAgent yes\n' > "$TEST_HOME/.ssh/config.local"
  local forwarding_test=""
  check_advisory() {
    [ "$1" != security.ssh_agent_forwarding ] || forwarding_test="$3"
  }
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ -n "$forwarding_test" ]
  if eval "$forwarding_test"; then return 1; fi
  printf 'Host one.example.com\n  ForwardAgent yes\n' > "$TEST_HOME/.ssh/config.local"
  eval "$forwarding_test"
}

@test "security: an SSH config that ssh cannot read is not reported as safe" {
  echo "NoSuchSetting yes" > "$TEST_HOME/.ssh/config"
  local ran="" not_checked=""
  check_advisory() { [ "$1" != security.ssh_agent_forwarding ] || ran=yes; }
  check_not_checked() {
    [ "$1" != security.ssh_agent_forwarding ] || not_checked="$2"
  }
  source "$BATS_TEST_DIRNAME/../modules/security/doctor.sh"
  [ -z "$ran" ]
  [[ "$not_checked" == *"cannot read the SSH config"* ]]
}
