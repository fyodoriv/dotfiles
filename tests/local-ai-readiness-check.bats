#!/usr/bin/env bats

# Pin invariants of bin/local-ai-readiness-check
# This file tests the static properties of the readiness-check wrapper.
# It ensures the wrapper is executable, has the correct shebang, and uses set -uo pipefail.
# These tests verify the wrapper's basic structure and safety settings.

@test "readiness-check: wrapper exists, is executable" {
  [ -x bin/local-ai-readiness-check ]
}

@test "readiness-check: has correct shebang" {
  head -1 bin/local-ai-readiness-check | grep -E '^#!/bin/bash$'
}

@test "readiness-check: declares set -uo pipefail" {
  grep -E 'set -uo pipefail' bin/local-ai-readiness-check
}

@test "readiness delegates model policy to local-models and probes only Ollama" {
  grep -Fq '/api/tags' bin/local-ai-readiness-check
  grep -Fq '"$local_models" status' bin/local-ai-readiness-check
  ! grep -Eq ':1234|memsize|EXPECTED_SMALL' bin/local-ai-readiness-check
}

@test "a standalone copy tells the user to run the readiness check from the checkout" {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cp bin/local-ai-readiness-check "$BATS_TEST_TMPDIR/bin/"
  run /bin/bash "$BATS_TEST_TMPDIR/bin/local-ai-readiness-check"
  [ "$status" -eq 1 ]
  [ "$output" = 'Dotfiles helpers are missing. Run bin/local-ai-readiness-check from the dotfiles checkout.' ]
}

_readiness_fixture() {
  export HOME="$BATS_TEST_TMPDIR/home"
  export PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin"
  export LOCAL_MODELS_ROOTS="$HOME/apps" LOCAL_MODELS_OPENCODE="$HOME/opencode.json"
  export LOCAL_MODELS_EXTRA="$HOME/reserved" LOCAL_MODELS_MANIFESTS="$HOME/manifests"
  mkdir -p "$HOME" "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/bash\nprintf "NAME ID SIZE MODIFIED\\n"\n' > "$BATS_TEST_TMPDIR/bin/ollama"
  printf '#!/bin/bash\necho 1.14.2\n' > "$BATS_TEST_TMPDIR/bin/opencode"
  printf '#!/bin/bash\necho "$READY_LOCAL_AI_AGENTS"\n' > "$BATS_TEST_TMPDIR/bin/chezmoi"
  printf '#!/bin/bash\nexit 1\n' > "$BATS_TEST_TMPDIR/bin/launchctl"
  printf '#!/bin/bash\n[[ "$*" == *:11434/api/tags ]]\n' > "$BATS_TEST_TMPDIR/bin/curl"
  printf '#!/bin/bash\nexit 0\n' > "$BATS_TEST_TMPDIR/bin/oc"
  chmod +x "$BATS_TEST_TMPDIR/bin/"*
}

@test "readiness skips the OpenCode launch agent, plist, and port when the profile turns them off" {
  _readiness_fixture
  export READY_LOCAL_AI_AGENTS=false
  run /bin/bash bin/local-ai-readiness-check
  [ "$status" -eq 0 ]
  [[ "$output" == *'off on purpose'* ]]
  [[ "$output" != *'NOT bootstrapped'* && "$output" != *'MISSING'* && "$output" != *'not reachable on :4096'* ]]
}

@test "readiness still fails on an enabled legacy job with no agent, plist, or listener" {
  _readiness_fixture
  export READY_LOCAL_AI_AGENTS=true
  run /bin/bash bin/local-ai-readiness-check
  [ "$status" -eq 1 ]
  [[ "$output" == *'NOT bootstrapped'* && "$output" == *'MISSING'* && "$output" == *'not reachable on :4096'* ]]
}

@test "readiness distinguishes a stopped managed service from a failed status probe" {
  _readiness_fixture
  export READY_LOCAL_AI_AGENTS=true
  cat > "$BATS_TEST_TMPDIR/bin/opencode" <<'SH'
#!/bin/bash
case "$*" in
  --version) echo 2.2.6 ;;
  'service status') [ "${READY_STATUS_ERROR:-0}" = 0 ] && echo stopped ;;
  *) exit 7 ;;
esac
SH
  run /bin/bash bin/local-ai-readiness-check
  [ "$status" -eq 0 ]
  [[ "$output" == *'off on purpose (starts on demand)'* ]]

  export READY_STATUS_ERROR=1
  run /bin/bash bin/local-ai-readiness-check
  [ "$status" -eq 1 ]
  [[ "$output" == *'OpenCode shared service status could not be read'* ]]
}
