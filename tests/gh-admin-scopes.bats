#!/usr/bin/env bats
load test_helper

DOCTOR="$BATS_TEST_DIRNAME/../modules/git/doctor.sh"

@test "doctor and chezmoi config default gh_admin_scopes to false" {
  grep -q '{{ dig "gh_admin_scopes" false . }}' "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor"
  grep -q '{{- $ghAdminScopes := false -}}' "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
  grep -q 'hasKey . "gh_admin_scopes"' "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
  grep -q '^  gh_admin_scopes: {{ \$ghAdminScopes }}' "$BATS_TEST_DIRNAME/../.chezmoi.yaml.tmpl"
}

@test "doctor fails closed: unknown gh_admin_scopes means no admin scopes" {
  grep -q "dig \"gh_admin_scopes\" false . }}' 2>/dev/null || echo \"false\")" "$BATS_TEST_DIRNAME/../bin/dotfiles-doctor"
  ! grep -q 'gh auth refresh -h github.com -s delete_repo' "$DOCTOR"
}
