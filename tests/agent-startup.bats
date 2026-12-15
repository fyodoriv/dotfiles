#!/usr/bin/env bats

setup() {
  unset BASH_ENV CHEZMOI_SOURCE_DIR CHEZMOI_WORKING_TREE
  export HOME="$BATS_TEST_TMPDIR/home"
  export PATH="$HOME/.local/bin:$PATH"
  mkdir -p "$HOME/.local/bin"
  cd "$BATS_TEST_DIRNAME/.."
}

render_agents() {
  [ -f .chezmoiscripts/run_after_install_agent_clis.sh.tmpl ] || return 1
  {
    printf '{{- $_ := set . "owner_machine" %s -}}\n' "${3:-true}"
    printf '{{- $_ := set . "use_local_ai" false -}}\n'
    printf '{{- $_ := set . "local_ai_agents" %s -}}\n' "$1"
    printf '{{- $_ := set . "is_enterprise" %s -}}\n' "$2"
    cat .chezmoiscripts/run_after_install_agent_clis.sh.tmpl
  } | chezmoi execute-template > "$HOME/install"
}

@test "owner agent setup installs missing CLIs and repairs pipx aider once without model downloads" {
  render_agents true false
  cat > "$HOME/.local/bin/aider" <<'SH'
#!/bin/bash
[ -f "$HOME/repaired" ] && exit 0
echo "ModuleNotFoundError: No module named 'pyaudioop'" >&2
exit 1
SH
  cat > "$HOME/.local/bin/pipx" <<'SH'
#!/bin/bash
echo "$*" >> "$HOME/log"
case "$1" in
  list) echo "aider-chat 0.86.2" ;;
  inject) touch "$HOME/repaired" ;;
esac
SH
  for tool in npm uv; do
    cat > "$HOME/.local/bin/$tool" <<'SH'
#!/bin/bash
echo "$*" >> "$HOME/log"
case "$*" in
  *kimi-code*) cli=kimi ;;
  *openhands*) cli=openhands ;;
  *) exit 1 ;;
esac
printf '#!/bin/bash\nexit 0\n' > "$HOME/.local/bin/$cli"
chmod +x "$HOME/.local/bin/$cli"
SH
  done
  chmod +x "$HOME"/.local/bin/*
  bash "$HOME/install"
  bash "$HOME/install"
  [ "$(grep -c '@moonshot-ai/kimi-code' "$HOME/log")" -eq 1 ]
  [ "$(grep -c 'tool install --python 3.12 --with authlib<2 openhands' "$HOME/log")" -eq 1 ]
  [ "$(grep -c 'inject aider-chat audioop-lts' "$HOME/log")" -eq 1 ]
  ! grep -q download "$HOME/log"
}

@test "agent setup skips opt-outs and enterprise machines" {
  local enabled enterprise owner
  while read -r enabled enterprise owner; do
    render_agents "$enabled" "$enterprise" "$owner"
    ! grep -Eq 'npm install|uv tool install|pipx inject' "$HOME/install"
  done <<'FLAGS'
false false true
true true true
true false false
FLAGS
}

@test "a different aider startup failure leaves the environment intact" {
  render_agents true false
  for cli in kimi openhands; do
    printf '#!/bin/bash\nexit 0\n' > "$HOME/.local/bin/$cli"
  done
  printf '#!/bin/bash\necho "config error" >&2\nexit 1\n' > "$HOME/.local/bin/aider"
  printf '#!/bin/bash\ntouch "$HOME/pipx-called"\n' > "$HOME/.local/bin/pipx"
  chmod +x "$HOME"/.local/bin/*
  run bash "$HOME/install"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Check aider --version"* ]]
  [ ! -f "$HOME/pipx-called" ]
}
