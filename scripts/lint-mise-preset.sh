#!/bin/bash
# Fail when the mise bootstrap preset declares an agentbrew-owned path
# (~/.claude, ~/.codex, MCP server config) or an MCP table (issue #977, G2).
# Usage: lint-mise-preset.sh [preset-dir]   (default: <repo>/mise)
set -euo pipefail
shopt -s nullglob

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PRESET_DIR="${1:-$ROOT/mise}"

if [ ! -d "$PRESET_DIR" ]; then
  echo "lint-mise-preset: missing preset directory: $PRESET_DIR" >&2
  exit 1
fi

bad="$(
  /usr/bin/perl -ne '
    next if /^\s*#/;
    s/(["\x27])(?:\\.|(?!\1).)*\1(*SKIP)(*F)|#.*//g;
    my $owned = /(?:^|[\x27"\/.\$}])(?:\.claude|\.codex|\.kiro|\.mcp\.json)(?:[\x27"\/\s,;\]}]|$)/i
      || /\.config\/(?:agentbrew|opencode)(?:[\x27"\/\s,;\]}]|$)/i
      || /(?:^|[\x27"\/])mcp\.json(?:[\x27"\s,;\]}]|$)/i
      || /claude_desktop_config\.json/i;
    my $mcp = /mcp_servers|mcpServers|\[\s*(?:bootstrap\.)?mcp(?:\.|\s*\])/i;
    my $writes = /\b(?:track|apply|add|cp|mv|ln|install|tee|mkdir|touch|rm|write)\b|>>?/;
    if ($mcp || ($owned && ($ARGV =~ /\.toml$/ || $writes))) {
      print "$ARGV:$.: $_";
    }
    $. = 0 if eof;
  ' "$PRESET_DIR"/*.toml "$PRESET_DIR"/hooks/*.sh 2>/dev/null || true
)"

if [ -n "$bad" ]; then
  echo "✗ mise preset declares agentbrew-owned paths or MCP config (agentbrew owns these):" >&2
  printf '%s\n' "$bad" >&2
  exit 1
fi

echo "✓ mise preset declares no agentbrew-owned paths"
