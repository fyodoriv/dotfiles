#!/usr/bin/env bats

setup() {
  root="$BATS_TEST_DIRNAME/.."
  mkdir -p "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/home"
  cat > "$BATS_TEST_TMPDIR/bin/security" <<'FAKE'
#!/bin/sh
echo called >> "$HOME/lookups"
[ "$1" = find-generic-password ] || exit 1
shift
if [ "$1" = -a ]; then
  [ "$2" = "$(whoami)" ] || exit 1
  shift 2
fi
case "$*" in
  '-s jira-personal-token -w') echo fixture-jira ;;
  '-s github-token -w') echo fixture-github ;;
  *) exit 1 ;;
esac
FAKE
  chmod 700 "$BATS_TEST_TMPDIR/bin/security"
}

run_shell() {
  run /usr/bin/env -i HOME="$BATS_TEST_TMPDIR/home" \
    PATH="$BATS_TEST_TMPDIR/bin:/usr/bin:/bin" zsh -efc '
      source "$1/home/zshenv.secrets.example"
      source "$1/home/zshrc.ai-tools"
    '"$1" zsh "$root"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "fresh zsh and its children get no Jira or GitHub token" {
  run_shell '
    zsh -fc "[[ ! -v JIRA_PERSONAL_TOKEN && ! -v GITHUB_TOKEN ]]"
    [[ ! -e "$HOME/lookups" ]]
  '
}

@test "jira-token reads Keychain only on request and leaves no export" {
  run_shell '
    [[ "$(jira-token)" = fixture-jira ]]
    [[ "$(cat "$HOME/lookups")" = called ]]
    [[ ! -v JIRA_PERSONAL_TOKEN ]]
  '
}

@test "the secrets example avoids shell exports of GitHub and Jira tokens" {
  ! grep -E 'export (GITHUB_TOKEN|JIRA_PERSONAL_TOKEN|JIRA_API_TOKEN)=' "$root/home/zshenv.secrets.example"
}

@test "MCP commands receive only their own token" {
  run_shell '
    "$1/bin/dotfiles-mcp-launch" --secret JIRA_PERSONAL_TOKEN=keychain:jira-personal-token -- \
      zsh -fc "[[ \$JIRA_PERSONAL_TOKEN = fixture-jira && ! -v GITHUB_TOKEN ]]"
    "$1/bin/dotfiles-mcp-launch" --secret GITHUB_TOKEN=keychain:github-token -- \
      zsh -fc "[[ \$GITHUB_TOKEN = fixture-github && ! -v JIRA_PERSONAL_TOKEN ]]"
  '
}
