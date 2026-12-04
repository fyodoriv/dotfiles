"""Owned files by feature area, with lines and commit churn (area table).

Usage, from the repo root: python3 docs/upstream-consolidation/areas.py [--dump]
Rules are ordered regexes on the path; the first match wins. A commit counts
once per area, so area commits add up to more than the total.
"""
import collections
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402

# The area table also counts the defaults data and settings files.
EXTRA = ["data/macos-defaults.json", "config/settings.yaml", ".chezmoi.yaml.tmpl", ".chezmoiignore", "dot_gitconfig.tmpl"]

R = [
 ("glove80", r"glove80"),
 ("chrome-browsers", r"chrome|browser|agent-tab|temp-browser|slack-draft|restore-focus|focus-steal|quit-(relay|watcher)"),
 ("company-overlay", r"enterprise|plugin|endpoint|adhoc-sign|link-.*-shim|python-tls|blocked-software|oss-readiness|leak|private-ref|signer|sign-uv|disable-blocked-node"),
 ("doctor-repair", r"modules/|dotfiles-doctor|dotfiles-validate|heal|launchagent-drift|check-all|dotfiles-audit|secret-scan|errors-log|coverage|lock-checked|launchagent-duplicates|reload-launchagents|fix-launchagent|pmset-drift|maxfiles|gui-path|dotfiles-config"),
 ("observability", r"metrics|stats|load-sampler|telemetry|morning|updates-landed|weekly-metrics|status|benchmark|proof|perf-gate|gate-timed|inventory-ledger"),
 ("local-ai", r"local-ai|local-models|ollama|mlx|local_llm|local-llm"),
 ("agent-integration", r"opencode|/oc$|mcp|memory|kimi|claude|codex|agentbrew|agent-hooks|agentfile|orca|learn-repos|agent-browser-session|dotfiles-agent-node|agent-session-env"),
 ("agent-performance", r"heavy-run|app-priority|realtime-hold|keepawake|cascade-caffeinate|amphetamine|graceful-restart|wake|sleepwatcher|network|resilience|podman|rancher|agent-scratch-prune|cleanup|cached-run|bats-affected|rust-affected|local-ai|local-models|ollama|mlx|opencode|oc$|mcp|memory|kimi|claude|codex|agentbrew|agent-hooks|agentfile|orca|agent-tmux|heal-stuck|launchctl-timeout|run-with-timeout|lock\.sh|learn-repos"),
 ("update-scheduler", r"upgrade|update|sync|topgrade|mas-|node-|pnpm|npm-global|uv-|git-maintain|tooling-sync|aws-gcloud|poetry|xcode"),
 ("install-backup", r"install|quickstart|bootstrap|uninstall|unmanage|apply-state|mac-baseline|refuse-foreign|gitconfig-user-migrate|self-reload|confirm|setup-dock|new-project|new-module|dotfiles-add|brew-add|defaults-add|run_once|brew"),
 ("system-defaults", r"macos|defaults|apply-defaults|trackpad|capslock|login-apps|spotlight|setup-dock"),
 ("terminal", r"ghostty|tmux|tigrc|atuin|starship|terminal|jetbrains|vscode|editor"),
 ("shell-cli", r"home/|zsh|dot_config|completion|direnv|cheat|note|timer|dotfiles-start|dotfiles-actions|^bin/dotfiles$|dotfiles-workspace|workspace|add-task|^bin/(gh|git|git-safe|pr|review|hotfix|land)$|contribute|strip-agent|push-error|colors|output|dotfiles-source-dir|dotfiles-arch|dotfiles-profile"),
 ("overrides", r"settings\.yaml|chezmoi\.yaml|chezmoiignore|gitconfig|profile"),
]


def area_of(path):
    for name, pattern in R:
        if re.search(pattern, path, re.I):
            return name
    return "other"


def main():
    files = common.owned_files() + EXTRA
    area = {f: area_of(f) for f in files}
    lines = {f: common.count_lines([f]) for f in files}
    churn, fixes = collections.Counter(), collections.Counter()
    for subject, changed in common.log(files):
        for a in {area[f] for f in changed if f in area}:
            churn[a] += 1
            fixes[a] += subject.startswith("fix")
    total, count = collections.Counter(), collections.Counter()
    for f, a in area.items():
        total[a] += lines[f]
        count[a] += 1
    print(f"{'area':20} {'files':>5} {'lines':>7} {'commits':>7} {'fix':>4}")
    for a, _ in total.most_common():
        print(f"{a:20} {count[a]:5} {total[a]:7} {churn[a]:7} {fixes[a]:4}")
    print("TOTAL", sum(count.values()), sum(total.values()))
    if "--dump" in sys.argv:
        for f in sorted(area):
            print(area[f], lines[f], f)


if __name__ == "__main__":
    main()
