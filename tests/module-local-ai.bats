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

@test "local-ai: doctor repairs signatures and both service checks in child shells without auto-pulling models" {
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
      local-ai.opencode_signature_valid) ;;
      local-ai.reserved_models_present)
        [ -z "$4" ] || return 1
        [[ "$5" == *"ollama pull"* && "$5" == *"local-models ensure"* ]] || return 1
        if eval "$3"; then return 1; fi
        return 0 ;;
      *) return 0 ;;
    esac
    if eval "$3"; then return 1; fi
    _fix "$1" "$4" "$3"
  }
  source "$DOTFILES_DIR/modules/local-ai/doctor.sh"
  [ "$(cat "$TEST_DIR/fixed")" = "local-ai.opencode_signature_valid
local-ai.opencode_serve_agent_loaded
local-ai.opencode_serve_api" ]
  [ ! -f "$HOME/installed" ]
}

@test "local-ai: prune advisory honors local_models_prune_days in both check and hint" {
  export LOCAL_AI_AGENTS=true
  LIST_MODE=true
  mkdir -p "$DOTFILES_DIR/bin"
  local days pred hint seen
  for days in 14 7 0; do
    printf '#!/bin/bash\nprintf "%%s\\n" "%s"\n' "$days" > "$TEST_DIR/chezmoi"
    chmod +x "$TEST_DIR/chezmoi"
    cat > "$DOTFILES_DIR/bin/local-models" <<'SH'
#!/bin/bash
case "$1" in
  prune)
    if [ "${2:-}" = "--yes" ]; then
      printf '%s\n' "$@" >> "$HOME/prune-args"
    fi
    if [ "${2:-}" = "--min-age-days" ] && [ "${3:-}" != "0" ]; then
      echo "would remove unreserved model: fixture:7b (4.2 GB, 30 days old)"
    fi ;;
esac
SH
    chmod +x "$DOTFILES_DIR/bin/local-models"
    rm -f "$HOME/prune-args"
    pred="" hint="" seen=""
    check_advisory() {
      [ "$1" = local-ai.no_unreserved_models ] || return 0
      seen=yes
      pred="$3"
      hint="$4"
    }
    PATH="$TEST_DIR:$PATH" source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
    [ "$seen" = yes ]
    [[ "$pred" == *"_no_prunable_models"* ]]
    [[ "$hint" == *"prune --yes --min-age-days $days"* ]]
    if [ "$days" = 0 ]; then
      bash -c "$pred"
    else
      if bash -c "$pred"; then
        echo "advisory passed despite an unreserved model older than $days days"
        return 1
      fi
    fi
    eval "$hint"
    [ "$(cat "$HOME/prune-args")" = "$(printf '%s\n' prune --yes --min-age-days "$days")" ]
  done
}

@test "local-ai: the extra engine advisory cannot uninstall anything in fix mode" {
  mkdir -p "$HOME/Applications/LM Studio.app"
  local seen=""
  check_advisory() {
    [ "$1" = local-ai.single_engine ] || return 0
    seen=yes
    if eval "$3"; then return 1; fi
    if [[ "$4" != "LM Studio is unsupported. The owner can choose whether to remove it." ||
          "$4" == *"rm -rf"* || "$4" == *"brew uninstall"* ]]; then
      return 1
    fi
  }
  FIX_MODE=true
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [ "$seen" = yes ]
  [ -d "$HOME/Applications/LM Studio.app" ]
}

@test "local-ai: the extra engine advisory passes when LM Studio is absent" {
  local seen=""
  check_advisory() {
    [ "$1" = local-ai.single_engine ] || return 0
    seen=yes
    eval "$3"
  }
  FIX_MODE=true
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [ "$seen" = yes ]
}

@test "local-ai: guidance is shown as advice, never run as a repair" {
  _ollama_installed() { return 0; }
  _ollama_up() { return 1; }
  local seen=0 bad=""
  check_advisory() { :; }
  check() {
    case "$1" in local-ai.oc_alias|local-ai.opencode_tools_enabled)
      seen=$((seen + 1))
      [ -z "$4" ] && [ -n "${5:-}" ] || bad="$bad $1" ;;
    esac
  }
  source "$TEST_DOTFILES/modules/local-ai/doctor.sh"
  [ "$seen" -eq 2 ]
  [ -z "$bad" ]
}
