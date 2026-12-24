#!/usr/bin/env bats
# The dashboards are opt-in, read only and local only.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
LA_TMPL="$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
BIN="$REPO_ROOT/bin/dotfiles-mac-dashboard"

_gate() {
  DASHBOARDS="$1"
  launchagent_preference_off() { return 1; }
  eval "$(sed -n '/^should_skip_agent() {/,/^}/p' "$LA_TMPL")"
}

@test "dashboards off skips both jobs" {
  _gate false
  should_skip_agent mac-dashboard
  should_skip_agent agentsview
}

@test "dashboards on loads the Mac page" {
  _gate true
  run should_skip_agent mac-dashboard
  [ "$status" -eq 1 ]
}

@test "the snapshot holds program names, never arguments" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.run = lambda *a: "7 1.5 2048 sleep\n" if a[0] == "ps" else (
    "queue 1: pid=2 cwd=/x/repo/tree cmd=make TOKEN=example (waiting: behind)\n")
assert m.processes()["cpu"][0] == {"pid": 7, "cpu": 1.5, "mb": 2, "name": "sleep"}
jobs = m.heavy()["jobs"]
assert jobs == [{"where": "queue 1", "project": "repo/tree", "state": "waiting", "detail": "behind"}], jobs
PY
}

@test "check names every viewer that does not answer" {
  run python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.board_on = lambda: False
m.PROBES = {"agentsview": "http://127.0.0.1:1/", "netdata": "http://127.0.0.1:1/"}
sys.exit(m.main(["check"]))
PY
  [ "$status" -eq 1 ]
  [ "$output" = "down: agentsview netdata" ]
}

@test "the board viewer serves nothing from a changed file" {
  run python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.BOARD_TOOL = sys.argv[2] + "/tool.py"
open(m.BOARD_TOOL, "w").write("raise SystemExit('ran a changed file')\n")
m.board_server(sys.argv[2], 8766)
PY
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not match its pinned hash"* ]]
}

@test "the board viewer is checked only when the board is on" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.PROBES = {}
m.BOARD_PORT = 1
m.board_on = lambda: False
assert m.down() == []
m.board_on = lambda: True
assert m.down() == ["agent-board"]
PY
}
