#!/usr/bin/env bats
# Tests for modules/local-ai/doctor.sh

load test_helper

setup() {
  TEST_DIR="$(mktemp -d)"
  TEST_HOME="$TEST_DIR/home"
  TEST_DOTFILES="$TEST_DIR/dotfiles"
  mkdir -p "$TEST_HOME" "$TEST_DOTFILES/modules/local-ai"
  cp "$BATS_TEST_DIRNAME/../modules/local-ai/doctor.sh" "$TEST_DOTFILES/modules/local-ai/"
  export HOME="$TEST_HOME"
  export DOTFILES_DIR="$TEST_DOTFILES"

  OVERRIDES_FILE="$TEST_DOTFILES/.overrides"; touch "$OVERRIDES_FILE"
  FIX_MODE=false; LIST_MODE=false
  pass_count=0; fail_count=0; fix_count=0; skip_count=0; warn_count=0
  pass()    { pass_count=$((pass_count + 1)); }
  fail()    { fail_count=$((fail_count + 1)); }
  fixed()   { fix_count=$((fix_count + 1)); }
  skipped() { skip_count=$((skip_count + 1)); }
  audit_warn() { warn_count=$((warn_count + 1)); }
  is_overridden() { grep -qx "$1" "$OVERRIDES_FILE" 2>/dev/null; }
  check() {
    local id="$1" desc="$2" test_cmd="$3" fix_cmd="${4:-}"
    $LIST_MODE && return; is_overridden "$id" && { skipped "$desc"; return; }
    if eval "$test_cmd" >/dev/null 2>&1; then pass "$desc"
    elif $FIX_MODE && [ -n "$fix_cmd" ]; then eval "$fix_cmd" >/dev/null 2>&1 && fixed "$desc" || fail "$desc"
    else fail "$desc"; fi
  }
  check_advisory() { check "$@"; }
}

teardown() { rm -rf "$TEST_DIR"; }

@test "local-ai: module file exists" {
  [ -f "$TEST_DOTFILES/modules/local-ai/doctor.sh" ]
}

@test "local-ai: fails when no inference engine is installed" {
  _ollama_installed() { return 1; }
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [ "$fail_count" -ge 1 ]
}

@test "local-ai: passes engine check when ollama is on PATH" {
  # Only test the engine detection logic — mock the functions
  _ollama_installed() { return 0; }
  _ollama_up() { return 1; }
  ollama() { return 0; }
  export -f ollama
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [ "$pass_count" -ge 1 ]
}

# ── opencode signature ───────────────────────────────────────────────
# macOS kills a binary whose code signature no longer matches its contents
# (launchd reports OS_REASON_CODESIGNING), so opencode-serve never answers.

_fake_opencode() {
  mkdir -p "$TEST_HOME/.opencode/bin"
  printf '#!/bin/sh\n' > "$TEST_HOME/.opencode/bin/opencode"
  chmod +x "$TEST_HOME/.opencode/bin/opencode"
  export PATH="$TEST_HOME/.opencode/bin:$PATH"
}

@test "local-ai: opencode signature check re-signs a broken binary in fix mode" {
  _fake_opencode
  CODESIGN_LOG="$TEST_DIR/codesign.log"
  codesign() {
    echo "$*" >> "$CODESIGN_LOG"
    [ "$1" = "--verify" ] && return 1
    return 0
  }
  FIX_MODE=true
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  grep -q -- "--force --sign - $TEST_HOME/.opencode/bin/opencode" "$CODESIGN_LOG"
  [ "$fix_count" -ge 1 ]
}

@test "local-ai: opencode signature check passes for a valid signature" {
  _fake_opencode
  codesign() { return 0; }
  passed_descs=()
  pass() { pass_count=$((pass_count + 1)); passed_descs+=("$1"); }
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  printf '%s\n' "${passed_descs[@]}" | grep -q 'opencode binary code signature is valid'
}

@test "local-ai: opencode signature check fails without fix mode when the signature is broken" {
  _fake_opencode
  codesign() { [ "$1" = "--verify" ] && return 1; return 0; }
  failed_descs=()
  fail() { fail_count=$((fail_count + 1)); failed_descs+=("$1"); }
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  printf '%s\n' "${failed_descs[@]}" | grep -q 'opencode binary code signature is valid'
}

@test "local-ai: doctor repairs signatures, both service checks and reserved models in child shells" {
  load doctor-fix
  load_doctor_fix
  export LOCAL_AI_AGENTS=true
  LIST_MODE=true # Include model checks without contacting Ollama.
  mkdir -p "$DOTFILES_DIR/lib" "$DOTFILES_DIR/bin" "$HOME/.opencode/bin"
  cp "$BATS_TEST_DIRNAME/../lib/opencode-version.sh" "$DOTFILES_DIR/lib/"
  cat > "$HOME/.opencode/bin/opencode" <<'SH'
#!/bin/sh
case "$*" in
  --version) echo 2.0.0 ;;
  "service start") touch "$HOME/started" ;;
  "service status") [ -f "$HOME/started" ] && echo http://localhost ;;
  *) exit 1 ;;
esac
SH
  cat > "$DOTFILES_DIR/bin/local-models" <<'SH'
#!/bin/sh
case "$1" in
  ensure) touch "$HOME/installed" ;;
  check) test -f "$HOME/installed" ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$HOME/.opencode/bin/opencode" "$DOTFILES_DIR/bin/local-models"
  # A different PATH binary must never take precedence over the managed one.
  ln -s /usr/bin/false "$DOTFILES_DIR/bin/opencode"
  export PATH="$DOTFILES_DIR/bin:$PATH"
  codesign() {
    case "$*" in
      "--force --sign - $HOME/.opencode/bin/opencode") touch "$HOME/signed" ;;
      "--verify $HOME/.opencode/bin/opencode") test -f "$HOME/signed" ;;
      *) return 1 ;;
    esac
  }
  export -f codesign
  check_advisory() { :; }
  check() {
    case "$1" in
      local-ai.opencode_serve_agent_loaded|local-ai.opencode_serve_api) rm -f "$HOME/started" ;;
      local-ai.opencode_signature_valid|local-ai.reserved_models_present) ;;
      *) return 0 ;;
    esac
    if eval "$3"; then return 1; fi
    _fix "$1" "$4" "$3"
  }
  source "$DOTFILES_DIR/modules/local-ai/doctor.sh"
  [ "$(cat "$TEST_DIR/fixed")" = "local-ai.opencode_signature_valid
local-ai.opencode_serve_agent_loaded
local-ai.opencode_serve_api
local-ai.reserved_models_present" ]
}

@test "local-ai: the extra engine advisory cannot uninstall anything in fix mode" {
  mkdir -p "$HOME/Applications/LM Studio.app"
  check_advisory() {
    if [ "$1" = local-ai.single_engine ]; then
      ! eval "$3"
      [[ "$4" == "LM Studio is unsupported. The owner can choose whether to remove it." ]]
      printf '%s\n' "$4"
    fi
  }
  FIX_MODE=true
  run source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [[ "$output" == *"LM Studio is unsupported. The owner can choose whether to remove it."* ]]
  [ -d "$HOME/Applications/LM Studio.app" ]
}
