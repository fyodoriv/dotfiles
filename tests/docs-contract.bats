#!/usr/bin/env bats
# Docs contract: the agent guide stays a short router, every top-level doc is
# on the docs map, and the README opens with a quickstart and the map link.
# The contract is shared with agentbrew (its docs/agent-guide-baseline.md).

DOTFILES_DIR="$BATS_TEST_DIRNAME/.."
AGENT_GUIDE_MAX_BYTES=10000

@test "docs contract: VISION.md lists Ollama alone for local text models" {
  local vision="$DOTFILES_DIR/VISION.md"
  grep -E 'Ollama for local (text )?models' "$vision"
  run grep -Ei 'LM[[:space:]-]*Studio' "$vision"
  [ "$status" -eq 1 ]
}

@test "docs contract: AGENTS.md has the required H2 sections in order" {
  local expected actual
  expected=$'## Start here\n## Commands\n## Where to change what\n## Rules\n## Gotchas\n## Delivery\n## Docs upkeep'
  actual="$(grep -E '^## ' "$DOTFILES_DIR/AGENTS.md")"
  [ "$actual" = "$expected" ] || {
    echo "expected:"; echo "$expected"; echo "actual:"; echo "$actual"
    return 1
  }
}

@test "docs contract: AGENTS.md stays within the always-loaded byte budget" {
  local bytes
  bytes="$(wc -c <"$DOTFILES_DIR/AGENTS.md" | tr -d ' ')"
  [ "$bytes" -le "$AGENT_GUIDE_MAX_BYTES" ] || {
    echo "AGENTS.md is $bytes bytes; budget is $AGENT_GUIDE_MAX_BYTES. Move detail into docs/ and link it."
    return 1
  }
}

@test "docs contract: CLAUDE.md resolves to AGENTS.md" {
  [ -L "$DOTFILES_DIR/CLAUDE.md" ]
  [ "$(readlink "$DOTFILES_DIR/CLAUDE.md")" = "AGENTS.md" ]
}

@test "docs contract: every top-level docs/*.md is on the docs map" {
  local map="$DOTFILES_DIR/docs/README.md" doc name missing=""
  [ -f "$map" ]
  for doc in "$DOTFILES_DIR"/docs/*.md; do
    name="$(basename "$doc")"
    [ "$name" = "README.md" ] && continue
    grep -qF "]($name)" "$map" || missing="$missing $name"
  done
  [ -z "$missing" ] || {
    echo "add a row to docs/README.md for:$missing"
    return 1
  }
}

@test "docs contract: every link on the docs map resolves" {
  local map="$DOTFILES_DIR/docs/README.md" target broken=""
  while IFS= read -r target; do
    case "$target" in http*|\#*) continue ;; esac
    [ -e "$DOTFILES_DIR/docs/${target%%#*}" ] || broken="$broken $target"
  done < <(grep -oE '\]\([^)]+\)' "$map" | sed -E 's/^\]\((.*)\)$/\1/')
  [ -z "$broken" ] || {
    echo "broken links on docs/README.md:$broken"
    return 1
  }
}

@test "docs contract: shell secrets start private under umask 022" {
  cd "$DOTFILES_DIR"
  export HOME="$BATS_TEST_TMPDIR"
  umask 022
  grep -Fq 'install -m 600 home/zshenv.secrets.example ~/.zshenv.secrets' README.md
  install -m 600 home/zshenv.secrets.example ~/.zshenv.secrets
  [ "$(stat -c %a ~/.zshenv.secrets 2>/dev/null || stat -f %Lp ~/.zshenv.secrets)" = 600 ]
}

@test "docs contract: shell secrets use Keychain for passwords" {
  local example="$DOTFILES_DIR/home/zshenv.secrets.example"
  grep -Fq 'security find-generic-password' "$example"
  ! grep -Eq 'export [A-Z_]+_PASSWORD=' "$example"
}

@test "docs contract: README opens with a quickstart and the docs map link" {
  local head
  head="$(head -n 60 "$DOTFILES_DIR/README.md")"
  grep -q '^```bash' <<<"$head"
  grep -qF '(docs/README.md)' <<<"$head"
}

@test "docs contract: README opens with one agent prompt that installs or updates through INSTALL.md (#301)" {
  local first
  first="$(awk '/^```/{if (f) exit; f=1; next} f' "$DOTFILES_DIR/README.md")"
  [ "$(awk '/^```/{print; exit}' "$DOTFILES_DIR/README.md")" = '```text' ]
  grep -qF 'blob/HEAD/INSTALL.md' <<<"$first"
  grep -qF 'dotfiles doctor' <<<"$first"
  [ "$(grep -c '^```text' "$DOTFILES_DIR/README.md")" -ge 1 ]
}

@test "docs contract: README's first bash block is the one-line install and ends with the doctor" {
  local first
  first="$(awk '/^```bash/{f=1; next} f && /^```/{exit} f' "$DOTFILES_DIR/README.md")"
  [ "$(printf '%s\n' "$first" | grep -c .)" -eq 1 ] || { echo "first block is not one line: $first"; return 1; }
  grep -qF 'bin/dotfiles-install run --yes' <<<"$first" || { echo "first block does not run the installer: $first"; return 1; }
  grep -qE 'dotfiles-doctor$' <<<"$first" || { echo "first block does not end with the doctor: $first"; return 1; }
  # Safe to run again: an existing clone is reused, not cloned over.
  grep -qF '[ -d ~/apps/dotfiles ] || git clone' <<<"$first" || { echo "first block is not safe to re-run: $first"; return 1; }
}

@test "docs contract: deletion instructions keep commit hooks enabled (#1093)" {
  cd "$DOTFILES_DIR"
  run rg -n -- '(git commit|[Bb]ypass|[Cc]ommit with).*--no-verify' \
    CONTRIBUTING.md docs/faq.md docs/security-model.md docs/user-stories/ docs/forking-guide.md
  [ "$status" -eq 1 ] || { echo "$output"; return 1; }
}

@test "Orca setup is discoverable from the docs map and worktree rules" {
  local guide="$DOTFILES_DIR/docs/orca.md"
  grep -Fq '(orca.md)' "$DOTFILES_DIR/docs/README.md"
  grep -Fq '(docs/orca.md)' "$DOTFILES_DIR/AGENTS.md"
  grep -Fq 'orca skills install' "$guide"
  grep -Fq 'dotfiles doctor --module orca' "$guide"
  grep -Fq '(module-reference.md#orca-conditional)' "$guide"
}
