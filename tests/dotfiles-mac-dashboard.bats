#!/usr/bin/env bats
# The dashboards are opt-in, read only and local only.

load test_helper

REPO_ROOT="$BATS_TEST_DIRNAME/.."
LA_TMPL="$REPO_ROOT/.chezmoiscripts/run_onchange_launchagents.sh.tmpl"
BIN="$REPO_ROOT/bin/dotfiles-mac-dashboard"

@test "the session-list example bounds local reads and publishes only allowed metadata" {
  local skill="$REPO_ROOT/skills/mac-dashboards/SKILL.md"
  local example="$BATS_TEST_TMPDIR/list-example.sh"
  # Run the shipped shell function, so the fixture catches unsafe edits to the example.
  sed -n '/^list_session_page() ($/,/^)/p' "$skill" > "$example"
  [ -s "$example" ]
  [ "$(grep -c 'agentsview session list' "$skill")" -eq 1 ]

  cat > "$BATS_TEST_TMPDIR/gtimeout" <<'SH'
#!/bin/bash
[[ ${AGENTSVIEW_NO_DAEMON:-} == 1 && $1 == --kill-after=1s && $2 == 8s ]] || exit 91
shift 2
exec "$@"
SH
  cat > "$BATS_TEST_TMPDIR/agentsview" <<'SH'
#!/bin/bash
[[ $1 == session && $2 == list && $3 == --local && $4 == --json ]] || exit 92
shift 4
printf '%s\n' "$@" > "${0%/*}/args"
case ${FIXTURE_MODE:-} in
  malformed) printf '%s\n' '{"sessions":null,"first_message":"fixture private"}'; exit 0 ;;
  bad-cursor) printf '%s\n' '{"sessions":[],"next_cursor":{}}'; exit 0 ;;
esac
printf '%s\n' '{"next_cursor":"fixture cursor","total":50,"sessions":[{"agent":"codex","started_at":"2026-01-01T01:02:03Z","ended_at":null,"is_automated":false,"user_message_count":1,"termination_status":"awaiting_user","id":"fixture private","first_message":"fixture private","cwd":"/example/private","file_path":"/example/private","future_field":"fixture private"}]}'
if [[ ${FIXTURE_MODE:-} == timeout ]]; then
  printf '%s\n' 'fixture private stderr' >&2
  exit 124
fi
SH
  chmod +x "$BATS_TEST_TMPDIR/gtimeout" "$BATS_TEST_TMPDIR/agentsview"
  export PATH="$BATS_TEST_TMPDIR:$PATH"

  run bash -c 'source "$1"; shift; list_session_page "$@"' _ "$example" \
    --date 2026-01-01 --sort recent --limit 100 --cursor 'fixture previous cursor'
  [ "$status" -eq 0 ]
  printf '%s\n' "$output" | jq -e '. == {next_cursor:"fixture cursor",sessions:[{agent:"codex",started_at:"2026-01-01T01:02:03Z",ended_at:null,is_automated:false,user_message_count:1,termination_status:"awaiting_user"}]}'
  [ "$(tail -n 1 "$BATS_TEST_TMPDIR/args")" = 'fixture previous cursor' ]

  for mode in timeout malformed bad-cursor; do
    FIXTURE_MODE="$mode" run bash -c 'source "$1"; list_session_page --since 1d --limit 20' _ "$example"
    [ "$status" -ne 0 ]
    [ "$mode" != timeout ] || [ "$status" -eq 124 ]
    [ -z "$output" ]
  done
}

_gate() {
  DASHBOARDS="$1"
  launchagent_preference_off() { return 1; }
  eval "$(sed -n '/^should_skip_agent() {/,/^}/p' "$LA_TMPL")"
}

@test "dashboards off skips both jobs" {
  _gate false
  should_skip_agent mac-dashboard
  should_skip_agent agentsview
  should_skip_agent agent-board-web
}

@test "dashboards on loads the Mac page" {
  _gate true
  run should_skip_agent mac-dashboard
  [ "$status" -eq 1 ]
  run should_skip_agent agent-board-web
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

@test "Netdata chart freshness checks collection and complete bucket timestamps" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, io, json, sys
from urllib.parse import parse_qs, urlsplit
from unittest.mock import patch

m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
now = 100000
asked = []

def payload(sample_age=27, bucket_age=32, interval=1, bucket=5, io_chart=False):
    return {"last_entry": now - sample_age, "update_every": interval, "view_update_every": bucket,
            "result": {"labels": ["time", "in", "out"] if io_chart else ["time", "metric"],
                       "data": [[now - bucket_age, 1, -1] if io_chart else [now - bucket_age, 1]]}}

def urlopen(url, timeout):
    query = parse_qs(urlsplit(url).query)
    asked.append((query, timeout))
    value = charts[query["chart"][0]]
    if query.get("options") != ["jsonwrap"]:
        value = value.get("result", {})
    return io.StringIO(json.dumps(value))

charts = {"system.cpu": payload(), "disk_space./": payload(bucket_age=83, bucket=60),
          "system.io": payload(sample_age=420, bucket_age=420, io_chart=True)}
with patch.object(m.time, "time", return_value=now), patch.object(m.urllib.request, "urlopen", side_effect=urlopen):
    # A successful old HTTP response must not enter the current chart set.
    try:
        m.series("system.io")
    except Exception as error:
        assert type(error).__name__ == "StaleChartError", type(error).__name__
    else:
        raise AssertionError("accepted a seven-minute-old series as current")

    cpu = m.series("system.cpu")
    assert cpu == {"labels": ["metric"], "rows": [[now - 32, 1]]}
    assert m.series("disk_space./", 60, 1)["rows"] == [[now - 83, 1]]
    assert len(asked) == 3 and all(timeout == 5 for _, timeout in asked)
    assert asked[-1][0]["after"] == ["-60"] and asked[-1][0]["points"] == ["1"]

    stale_source = payload(sample_age=31, bucket_age=10)
    stale_bucket = payload(bucket_age=36)
    stale_bucket["result"]["data"].insert(0, [now - 5, None])
    no_time = payload()
    del no_time["last_entry"]
    empty = payload()
    empty["result"]["data"] = []
    for value, expected in [(stale_source, "StaleChartError"), (stale_bucket, "StaleChartError"),
                            (no_time, "ValueError"), (empty, "ValueError"), ({}, "ValueError")]:
        charts["system.cpu"] = value
        try:
            m.series("system.cpu")
        except Exception as error:
            assert type(error).__name__ == expected, (expected, type(error).__name__)
        else:
            raise AssertionError(f"expected {expected}")

    charts.update({chart: payload(sample_age=420, bucket_age=420) for chart in
                   ("system.cpu", "system.ram", "mem.swap", "disk_space./", "system.load")})
    with patch.object(m.sys, "platform", "darwin"), patch.object(m, "processes", return_value={}), \
         patch.object(m, "heavy", return_value={}), patch.object(m, "native_cpu", return_value={"busy_percent": 30}), \
         patch.object(m, "native_ram", return_value={"free_bytes": 1}), \
         patch.object(m, "native_swap", return_value={"used_bytes": 1}), \
         patch.object(m, "native_disk", return_value={"available_bytes": 1}):
        snapshot = m.snapshot()
    expected = {"cpu", "load", "ram", "swap", "io", "disk"}
    assert set(snapshot["errors"]) == {f"{key}: StaleChartError" for key in expected}
    assert set(snapshot["native"]) == expected - {"io"} and not expected.intersection(snapshot)
PY
}

@test "the JSON snapshot recovers native readings while keeping Netdata timeouts" {
  python3 - "$BIN" <<'PY'
import contextlib, importlib.machinery, io, json, subprocess, sys
from unittest.mock import patch

m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
commands = []
fixtures = {
    "iostat": "      cpu\n us sy id\n 40 40 20\n 25  5 70\n",
    "vm_stat": """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free: 100.
Pages active: 200.
Pages inactive: 300.
Pages wired down: 400.
Pages occupied by compressor: 50.
""",
    "sysctl": "total = 2.00G  used = 128.00M  free = 1920.00M  (encrypted)\n",
    "df": "Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/example 1000 300 700 30% /\n",
}

def run(cmd, **kwargs):
    tool = m.os.path.basename(cmd[0])
    commands.append(tool)
    if tool in fixtures:
        assert 0 < kwargs["timeout"] <= 3 and kwargs["check"]
        assert kwargs["env"]["LC_ALL"] == "C"
        if fixtures[tool] is None:
            raise subprocess.TimeoutExpired(cmd, kwargs["timeout"])
        return subprocess.CompletedProcess(cmd, 0, fixtures[tool])
    raise AssertionError(tool)

def netdata_times_out(*args, **kwargs):
    raise TimeoutError

def snapshot():
    with contextlib.redirect_stdout(io.StringIO()) as output:
        assert m.main(["json"]) == 0
    return json.loads(output.getvalue())

with patch.object(m.subprocess, "run", side_effect=run), patch.object(m, "series", side_effect=netdata_times_out), \
     patch.object(m.sys, "platform", "darwin"), patch.object(m.os, "getloadavg", return_value=(50, 20, 10)), \
     patch.object(m, "run", side_effect=lambda cmd, *args: "7 1.5 2048 sleep\n" if cmd == "ps" else
                  "queue 1: pid=2 cwd=/x/repo/tree cmd=make (waiting: behind)\n"):
    data = snapshot()
    metrics = {"cpu", "load", "ram", "swap", "io", "disk"}
    assert not metrics.intersection(data), sorted(data)
    assert set(data["errors"]) == {f"{key}: TimeoutError" for key in metrics}, data["errors"]
    assert data["oslo"] == [50, 20, 10]
    assert data["procs"]["cpu"][0]["name"] == "sleep"
    assert data["heavy"]["jobs"][0]["where"] == "queue 1"
    assert set(data.get("native", {})) == metrics - {"io"}, sorted(data.get("native", {}))
    assert data["native"]["load"] == {"source": "os.getloadavg", "averages": [50, 20, 10]}
    assert data["native"]["cpu"] == {"source": "iostat", "busy_percent": 30}
    assert data["native"]["ram"] == {"source": "vm_stat", "free_bytes": 1638400, "active_bytes": 3276800,
                                     "inactive_bytes": 4915200, "wired_bytes": 6553600, "compressed_bytes": 819200}
    assert data["native"]["swap"] == {"source": "sysctl vm.swapusage", "used_bytes": 134217728}
    assert data["native"]["disk"] == {"source": "df /", "available_bytes": 716800}
    assert sorted(commands) == sorted(fixtures)

    fixtures["df"] = "unrecognized output\n"
    fixtures["iostat"] = "      cpu\n us sy id\n 40 40 20\n"
    fixtures["sysctl"] = None
    data = snapshot()
    assert set(data["native"]) == {"load", "ram"}
    assert "disk (native df /): ValueError" in data["errors"]
    assert "cpu (native iostat): ValueError" in data["errors"]
    assert "swap (native sysctl vm.swapusage): TimeoutExpired" in data["errors"]

commands.clear()
series = {"labels": ["fixture"], "rows": [[1, 0]]}
with patch.object(m.subprocess, "run", side_effect=run), patch.object(m, "series", return_value=series), \
     patch.object(m, "run", return_value=""), patch.object(m.sys, "platform", "darwin"):
    data = snapshot()
    assert all(data[key] == series for key in metrics)
    assert data["errors"] == [] and "native" not in data and commands == []
PY
}

@test "Netdata I/O needs both directions and chart clocks cannot run ahead" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, io, json, sys
from unittest.mock import patch

m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
now = 100000

def check(chart, labels, values, source_delta, bucket_delta, error=None):
    response = {"last_entry": now + source_delta, "update_every": 1, "view_update_every": 5,
                "result": {"labels": labels, "data": [[now + bucket_delta, *values]]}}
    with patch.object(m.time, "time", return_value=now), \
         patch.object(m.urllib.request, "urlopen", return_value=io.StringIO(json.dumps(response))):
        try:
            m.series(chart)
        except ValueError as result:
            return type(result).__name__ == error
        return error is None

cases = {
    "missing write": check("system.io", ["time", "in"], [1], -1, -5, "IncompleteIOChartError"),
    "missing read": check("system.io", ["time", "out"], [1], -1, -5, "IncompleteIOChartError"),
    "future source": check("system.cpu", ["time", "user"], [1], 1001, -5, "FutureChartError"),
    "future bucket": check("system.cpu", ["time", "user"], [1], -1, 1001, "FutureChartError"),
    "bounded skew": check("system.cpu", ["time", "user"], [1], 1, 5),
    "both I/O directions": check("system.io", ["time", "in", "out"], [1, -1], -1, -5),
}
assert all(cases.values()), [case for case, passed in cases.items() if not passed]
PY
}

@test "check names every viewer that does not answer" {
  run python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.board_on = lambda: False
m.PROBES = {"agentsview": "http://127.0.0.1:1/", "netdata": "http://127.0.0.1:1/"}
m.RETRY_PAUSE = 0
sys.exit(m.main(["check"]))
PY
  [ "$status" -eq 1 ]
  [[ "$output" == *"agentsview: first ask failed"* ]]
  [ "${lines[${#lines[@]}-1]}" = "down: agentsview netdata" ]
}

@test "a page that is slow once and then answers is not down" {
  run python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
asks = []
class Slow(BaseHTTPRequestHandler):
    def do_GET(self):
        asks.append(self.path)
        if len(asks) == 1:
            time.sleep(3)
            return
        self.send_response(200); self.end_headers()
        self.wfile.write(b'{"startup_pending": false}')
    def log_message(self, *a): pass
s = ThreadingHTTPServer(("127.0.0.1", 0), Slow)
threading.Thread(target=s.serve_forever, daemon=True).start()
m.board_on = lambda: False
m.PROBES = {"agentsview": f"http://127.0.0.1:{s.server_port}/"}
m.PROBE_TIMEOUT, m.RETRY_PAUSE = 1, 0
code = m.main(["check"])
assert len(asks) == 2, asks
sys.exit(code)
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"agentsview: first ask failed"* ]]
  [ "${lines[${#lines[@]}-1]}" = "all dashboards answer" ]
}

@test "the Mac page probe asks no other program" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
def asked(*a, **k):
    raise AssertionError("the probe asked another program")
s = m.ThreadingHTTPServer(("127.0.0.1", 0), m.Handler)
m.PORT = s.server_port
threading.Thread(target=s.serve_forever, daemon=True).start()
m.run = m.series = m.snapshot = asked
assert m.MAC_PROBE == "http://127.0.0.1:8765/"
assert m.ask("mac-dashboard", m.MAC_PROBE.replace("8765", str(s.server_port))) is None
PY
}

@test "the Mac page shows current native readings only while their Netdata charts are absent" {
  node - "$REPO_ROOT/lib/mac-dashboard.html" <<'JS'
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const script = fs.readFileSync(process.argv[2], 'utf8').match(/<script>([\s\S]*?)<\/script>/)[1];
const series = (labels, values) => ({ labels, rows: [[1, ...values]] });
const common = {
  cores: 10,
  oslo: [6, 4, 2],
  procs: { cpu: [{ name: 'fixture-program', cpu: 12, mb: 20, pid: 1 }], mem: [] },
  heavy: { jobs: [], notes: ['fixture queue idle'] },
};

const native = {
  load: { source: 'os.getloadavg', averages: common.oslo },
  cpu: { source: 'iostat', busy_percent: 30 },
  ram: { source: 'vm_stat', free_bytes: 512 * 1024 ** 2 },
  swap: { source: 'sysctl vm.swapusage', used_bytes: 0 },
  disk: { source: 'df /', available_bytes: 40 * 1024 ** 3 },
};
const card = (title, value, source) =>
  `<h2>${title}</h2><div class="big">${value}</div><div class="sub">Current · ${source}</div>`;
const nativeCards = [
  card('CPU busy', '30%', 'iostat'),
  card('Free memory pages', '512.0 MiB', 'vm_stat'),
  card('Swap used', '0 B', 'sysctl vm.swapusage'),
  card('Disk /', '40.0 GiB free', 'df /'),
];

async function render(...snapshots) {
  let nextTick;
  let serviceReads = 0;
  let firstTickDone;
  const firstTick = new Promise(resolve => { firstTickDone = resolve; });
  const nodes = { tiles: {}, tables: {}, status: {}, 'background-status': {} };
  const startup = vm.runInNewContext(script, {
    document: { getElementById: id => nodes[id] },
    fetch: async url => {
      if (url === '/background-services') {
        serviceReads++;
        return { ok: true, json: async () => ({ status: 'off', services: [] }) };
      }
      assert.equal(url, '/data');
      const snapshot = snapshots.shift();
      if (snapshot instanceof Error) throw snapshot;
      return { json: async () => snapshot };
    },
    setTimeout: (callback, delay) => {
      assert.equal(delay, 5000);
      nextTick = callback;
      firstTickDone();
    },
  });
  await Promise.all([startup, firstTick]);
  const frames = [];
  while (true) {
    frames.push({ tiles: nodes.tiles.innerHTML, tables: nodes.tables.innerHTML, status: nodes.status.textContent });
    if (!snapshots.length) {
      assert.equal(serviceReads, 1, 'background services read once per page');
      return frames;
    }
    await nextTick();
  }
}

(async () => {
  const healthySnapshot = {
    ...common,
    errors: [],
    load: series(['load1', 'load5', 'load15'], [2, 1, 0.5]),
    cpu: series(['user', 'system'], [25, 5]),
    ram: series(['free', 'active', 'compressor'], [512, 1024, 512]),
    swap: series(['used'], [1024]),
    disk: series(['avail', 'used'], [90, 10]),
    io: series(['read', 'write'], [1024, -512]),
  };
  const [healthy] = await render(healthySnapshot);
  for (const title of ['CPU busy', 'Memory used', 'Swap used', 'Disk /', 'Disk traffic']) {
    assert.ok(healthy.tiles.includes(title), title);
  }
  assert.ok(healthy.tiles.includes('aria-label="Load, last 10 minutes"'));
  assert.match(healthy.status, /charts show 10 min/);
  assert.doesNotMatch(healthy.tiles, /missing|not answering/i);
  assert.ok(!healthy.status.includes('FAILED'));

  const [mixed, diskOnly] = await render(
    { ...healthySnapshot, load: null, errors: ['load: TimeoutError'] },
    { ...common, disk: healthySnapshot.disk, errors: ['load: TimeoutError'] },
  );
  assert.match(mixed.tiles, /6\.00.*from macOS.*Load chart missing\. Retrying in 5 s\./);
  assert.doesNotMatch(mixed.tiles, /Netdata is not answering/);
  assert.match(mixed.tiles, /aria-label="CPU, last 10 minutes"/);
  assert.match(mixed.status, /charts show 10 min.*load: TimeoutError/);
  assert.doesNotMatch(diskOnly.tiles, /Netdata is not answering/);
  assert.doesNotMatch(diskOnly.status, /charts show/);

  const errors = ['load: TimeoutError', 'cpu: TimeoutError', 'ram: StaleChartError',
    'swap: TimeoutError', 'disk: StaleChartError', 'io: IncompleteIOChartError'];
  const degradedSnapshot = { ...common, errors, native };
  const [degraded, offline, recovered] = await render(
    degradedSnapshot, new Error('fixture disconnected'), healthySnapshot,
  );
  assert.ok(degraded.tiles.includes('6.00') && degraded.tiles.includes('from macOS'));
  assert.match(degraded.tiles, /Netdata is not answering\. Retrying in 5 s\./);
  assert.doesNotMatch(degraded.status, /charts show/);
  assert.ok(!degraded.tiles.includes('<svg') && !degraded.tiles.includes('Disk traffic'));
  assert.ok(degraded.status.includes('FAILED: ' + errors.join(', ')));
  assert.equal(degraded.tables, healthy.tables);
  assert.ok(degraded.tables.includes('fixture-program') && degraded.tables.includes('fixture queue idle'));
  const rendered = nativeCards.filter(markup => degraded.tiles.includes(markup));
  assert.equal(rendered.length, 4, 'expected 4 current native cards');
  assert.ok(!degraded.tiles.includes('Memory used'));
  assert.equal(offline.tiles, degraded.tiles);
  assert.match(offline.status, /Numbers below are old/);
  assert.equal(recovered.tiles, healthy.tiles);
  assert.ok(!recovered.status.includes('FAILED'));

  const [partial] = await render({
    ...degradedSnapshot,
    cpu: healthySnapshot.cpu,
    native: {
      ...native,
      ram: { source: 'vm_stat', active_bytes: 1024 ** 3 },
      swap: { source: 'sysctl vm.swapusage', used_bytes: null },
      disk: { source: 'df /', available_bytes: 0 },
    },
  });
  assert.match(partial.tiles, /aria-label="CPU, last 10 minutes"/);
  assert.ok(!partial.tiles.includes('iostat'));
  assert.ok(!partial.tiles.includes('Free memory pages') && !partial.tiles.includes('Swap used'));
  assert.ok(partial.tiles.includes(card('Disk /', '0 B free', 'df /')));

  const [missing] = await render({ ...common, errors });
  assert.equal((missing.tiles.match(/<h2>/g) || []).length, 1);
  assert.ok(missing.status.includes('FAILED: ' + errors.join(', ')));
})().catch(error => { console.error(error); process.exitCode = 1; });
JS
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
m.board_files = lambda: True
m.RETRY_PAUSE = 0
assert m.down() == ["agent-board"]
PY
}

@test "the queue reader retains unknown usage and queue warnings (#1756)" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
warnings = [part + " unknown. Check access to the heavy-run state directory."
            for part in ("Slot usage", "Queue")]
m.run = lambda *a: "\n".join(warnings)
assert m.heavy()["notes"] == warnings
PY
}

@test "the queue reader reads every kind of heavy-run status line" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.run = lambda *a: "\n".join([
    "busy: 2/2 slots",
    "slot 1: 13:49:11 pid=1 cwd=/x/My Project/tree cmd=make (test) (running: 12s)",
    "slot 2: 13:49:12 pid=2 cwd=/x/repo/a cmd=make (running: 9s) (paused: memory low (2%))",
    "slot 3 (older heavy-run): 13:49:13 pid=3 cwd=/x/repo/b cmd=make (running: 7s)",
    "queue 1: pid=4 cwd=/x/repo/c cmd=make (waiting: no free slot (1/1 busy))",
    "exclusive: 13:49:14 pid=5 cwd=/x/repo/d cmd=make bench (running: 3s)",
])
got = [(j["where"], j["project"], j["state"], j["detail"]) for j in m.heavy()["jobs"]]
assert got == [
    ("slot 1", "My Project/tree", "running", "12s"),
    ("slot 2", "repo/a", "paused", "memory low (2%)"),
    ("slot 3", "repo/b", "running", "7s"),
    ("queue 1", "repo/c", "waiting", "no free slot (1/1 busy)"),
    ("exclusive", "repo/d", "running", "3s"),
], got
PY
}

@test "check refuses another server on the Mac page port" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
class Other(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
    def log_message(self, *a): pass
s = HTTPServer(("127.0.0.1", 0), Other)
threading.Thread(target=s.serve_forever, daemon=True).start()
m.board_on = lambda: False
m.PROBES = {"mac-dashboard": f"http://127.0.0.1:{s.server_port}/"}
m.RETRY_PAUSE = 0
assert m.down() == ["mac-dashboard"], m.down()
PY
}

@test "the Mac page refuses a foreign Host header" {
  python3 - "$BIN" <<'PY'
import http.client, importlib.machinery, sys, threading
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
s = m.ThreadingHTTPServer(("127.0.0.1", 0), m.Handler)
m.PORT = s.server_port
threading.Thread(target=s.serve_forever, daemon=True).start()
def get(host):
    c = http.client.HTTPConnection("127.0.0.1", s.server_port, timeout=10)
    c.request("GET", "/", headers={"Host": host})
    return c.getresponse().status
assert get("evil.example.com") == 403
assert get(f"127.0.0.1:{s.server_port}") == 200
PY
}

# A stand-in for the pinned board program, with matching pins.
_fake_board() {
  cat > "$BATS_TEST_TMPDIR/fake_board.py" <<'PY'
import hashlib, importlib.machinery, pathlib, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
tmp = pathlib.Path(sys.argv[2])
(tmp / "tool.py").write_text("""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import sqlite3
DB_PATH = Path(__file__).with_name("cold.db")
class Board:
    def __init__(self, path, read_only=False):
        assert read_only
        self.path = path
    def snapshot(self):
        with sqlite3.connect(self.path.as_uri() + "?mode=ro", uri=True) as reader:
            return reader.execute("SELECT n FROM posts").fetchone()[0]
class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
""")
(tmp / "index.html").write_text("page")
sha = lambda name: hashlib.sha256((tmp / name).read_bytes()).hexdigest()
m.BOARD_TOOL, m.BOARD_TOOL_SHA = str(tmp / "tool.py"), sha("tool.py")
m.BOARD_WEB_SHA = {"index.html": sha("index.html")}
PY
}

@test "the board viewer refuses a foreign Host header" {
  _fake_board
  cat - >> "$BATS_TEST_TMPDIR/fake_board.py" <<'PY'
import http.client, socket, threading
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
module, _ = m.board_server(str(tmp), port)
s = module.HTTPServer(("127.0.0.1", port), module.Page)
threading.Thread(target=s.serve_forever, daemon=True).start()
def get(host):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    c.request("GET", "/", headers={"Host": host})
    return c.getresponse().status
assert get("evil.example.com") == 403
assert get(f"127.0.0.1:{port}") == 200
PY
  python3 "$BATS_TEST_TMPDIR/fake_board.py" "$BIN" "$BATS_TEST_TMPDIR"
}

@test "the board viewer refuses a changed web file" {
  _fake_board
  cat - >> "$BATS_TEST_TMPDIR/fake_board.py" <<'PY'
(tmp / "index.html").write_text("changed")
m.board_server(str(tmp), 8766)
PY
  run python3 "$BATS_TEST_TMPDIR/fake_board.py" "$BIN" "$BATS_TEST_TMPDIR"
  [ "$status" -eq 1 ]
  [[ "$output" == *"index.html does not match its pinned hash"* ]]
}

@test "the board viewer waits quietly while its web files are missing" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.BOARD_WEB = sys.argv[2] + "/no-web"
m.board_on = lambda: True
m.PROBES, m.BOARD_PORT = {}, 1
assert m.down() == [], m.down()
class Waited(Exception): pass
def wait(seconds): raise Waited
m.time.sleep = wait
try:
    m.serve_board(8766)
except Waited:
    pass
else:
    raise AssertionError("served without its web files")
PY
}

@test "a slow agent-board neither stops the board viewer nor hides it" {
  cat > "$BATS_TEST_TMPDIR/agent-board" <<'SH'
#!/bin/bash
echo x >> "${0%/*}/asks"
case $(($(wc -l < "${0%/*}/asks"))) in
  1) echo '{"status": "on"}' ;;
  3) echo '{"status": "off"}' ;;
  *) exec sleep 5 ;;
esac
SH
  chmod +x "$BATS_TEST_TMPDIR/agent-board"
  PATH="$BATS_TEST_TMPDIR:$PATH" python3 - "$BIN" "$BATS_TEST_TMPDIR/asks" <<'PY'
import importlib.machinery, subprocess, sys, threading, types
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.run = lambda *c: subprocess.run(c, capture_output=True, text=True, timeout=1).stdout
m.board_files = lambda: True
stopped, asked = threading.Event(), []
def stop(code):
    asked.append(len(open(sys.argv[2]).readlines()))
    stopped.set()
    raise SystemExit
m.os._exit = stop
m.time = types.SimpleNamespace(sleep=lambda seconds: None)
server = types.SimpleNamespace(web_server=lambda *a: stopped.wait(20))
m.board_server = lambda *a: (server, None)
m.serve_board(8766)
assert asked == [3], f"stopped after ask {asked}, not at the clear off answer"
m.PROBES, m.BOARD_PORT, m.RETRY_PAUSE = {}, 1, 0
assert m.down() == ["agent-board"], "a slow status call hid the board"
PY
}

@test "check refuses another server on the agentsview port" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
bodies = [b"<html>any path</html>", b"{}", b"7", b'{"startup_pending": false}']
class Any(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers(); self.wfile.write(bodies[0])
    def log_message(self, *a): pass
s = HTTPServer(("127.0.0.1", 0), Any)
threading.Thread(target=s.serve_forever, daemon=True).start()
got = []
while bodies:
    got.append(m.ask("agentsview", f"http://127.0.0.1:{s.server_port}/"))
    bodies.pop(0)
assert got == ["another server holds the port"] * 3 + [None], got
PY
}

@test "check names a session page that is open but gives no data" {
  run python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
assert m.PROBES["agentsview-data"].endswith("/api/v1/stats")
assert m.DATA_TIMEOUT < m.PROBE_TIMEOUT
class Stuck(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/data":
            time.sleep(5)
            return
        self.send_response(200); self.end_headers()
        self.wfile.write(b'{"startup_pending": false}')
    def log_message(self, *a): pass
s = ThreadingHTTPServer(("127.0.0.1", 0), Stuck)
threading.Thread(target=s.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{s.server_port}"
m.board_on = lambda: False
m.PROBES = {"agentsview": base + "/status", "agentsview-data": base + "/data"}
m.DATA_TIMEOUT, m.RETRY_PAUSE = 1, 0
sys.exit(m.main(["check"]))
PY
  [ "$status" -eq 1 ]
  [ "${lines[${#lines[@]}-1]}" = "down: agentsview-data" ]
}

@test "a data answer without session_count is not the session page" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
class Other(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200); self.end_headers()
        self.wfile.write(b'{"startup_pending": false}')
    def log_message(self, *a): pass
s = HTTPServer(("127.0.0.1", 0), Other)
threading.Thread(target=s.serve_forever, daemon=True).start()
got = m.ask("agentsview-data", f"http://127.0.0.1:{s.server_port}/")
assert got == "another server holds the port", got
PY
}

@test "agentsview is not a Background job" {
  # macOS slows the disk reads of a Background job: a sync then ran 40 minutes.
  run grep -A1 '<key>ProcessType</key>' "$REPO_ROOT/launchagents/com.dotfiles.agentsview.plist.tmpl"
  [[ "$output" == *"<string>Standard</string>"* ]]
}

@test "a Netdata chart with only empty rows is a failed part" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, io, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.urllib.request.urlopen = lambda *a, **k: io.BytesIO(
    b'{"labels": ["time", "load1"], "data": [[1, null], [2, null]]}')
m.processes = m.heavy = lambda: None
out = m.snapshot()
assert "load" not in out and "disk" not in out, out
assert "load: ValueError" in out["errors"], out
PY
}

@test "a job log keeps its last lines and stays the same file" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.machinery, os, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
m.LOG_DIR, m.LOG_LINES = sys.argv[2], 3
path = sys.argv[2] + "/agentsview.launchagent.log"
with open(path, "w") as f:
    f.write("".join(f"line {n}\n" for n in range(9)))
# launchd opens the log before the job starts and appends to it.
with open(path, "a") as held:
    m.trim_log("agentsview")
    held.write("next\n")
assert open(path).read() == "line 6\nline 7\nline 8\nnext\n"
m.trim_log("absent")
assert not os.path.exists(sys.argv[2] + "/absent.launchagent.log")
PY
}

@test "agentsview waits while another agentsview server runs" {
  cat > "$BATS_TEST_TMPDIR/agentsview" <<'SH'
#!/bin/bash
[ "$2" = status ] || exit 1
echo x >> "${0%/*}/asks"
if [ "$(($(wc -l < "${0%/*}/asks")))" -lt 3 ]; then
  echo "agentsview running at http://127.0.0.1:9"
else
  echo "No agentsview server is running."
fi
SH
  chmod +x "$BATS_TEST_TMPDIR/agentsview"
  PATH="$BATS_TEST_TMPDIR:$PATH" python3 - "$BIN" <<'PY'
import importlib.machinery, sys, types
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
naps = []
m.time = types.SimpleNamespace(sleep=naps.append)
assert m.run_agentsview(["agentsview", "serve"]) == 1
assert naps == [60, 60], naps
# Another exit code restarts at once, as before.
naps.clear()
assert m.run_agentsview(["bash", "-c", "exit 3"]) == 3
assert naps == [], naps
PY
}

@test "the agentsview job turns the Friction Log on and keeps the owner's choice" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.machinery, os, stat, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
os.environ["AGENTSVIEW_DATA_DIR"] = sys.argv[2]
path = sys.argv[2] + "/config.toml"
def config(text):
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o600)
def read():
    with open(path) as f:
        return f.read()

# No file yet: agentsview creates it, with its own secrets.
m.enable_friction_log()
assert not os.path.exists(path)

# The last line may have no newline.
config('name = "x"\n[other]\nkey = 1')
m.enable_friction_log()
assert read() == 'name = "x"\n[other]\nkey = 1\n\n[friction]\nenabled = true\n', read()
assert stat.S_IMODE(os.stat(path).st_mode) == 0o600
m.enable_friction_log()
assert read().count("[friction]") == 1

for chosen in ("[friction]\nenabled = false\n", "[friction.kata]\nauto_file = false\n",
               " [ friction ]\n", "friction.enabled = false\n", "friction = { enabled = false }\n"):
    config(chosen)
    m.enable_friction_log()
    assert read() == chosen, chosen
PY
}

@test "a board viewer with no status answer asks again soon" {
  python3 - "$BIN" <<'PY'
import importlib.machinery, sys, types
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
class Waited(Exception): pass
naps, answers = [], [None, False]
def nap(seconds):
    naps.append(seconds)
    if not answers:
        raise Waited
m.time = types.SimpleNamespace(sleep=nap)
m.board_on = lambda: answers.pop(0)
try:
    m.serve_board(8766)
except Waited:
    pass
assert naps == [30, 300], naps
PY
}

@test "the board viewer checks the bytes it sends and serves past an idle connection" {
  _fake_board
  cat - >> "$BATS_TEST_TMPDIR/fake_board.py" <<'PY'
import http.client, socket, threading
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
module, _ = m.board_server(str(tmp), port)
class Files(module.Page):
    def reply(self, status, payload, content_type):
        self.send_response(status); self.end_headers(); self.wfile.write(payload)
    def do_GET(self):
        self.reply(200, (tmp / "index.html").read_bytes(), "text/html; charset=utf-8")
s = module.HTTPServer(("127.0.0.1", port), Files)
threading.Thread(target=s.serve_forever, daemon=True).start()
def get():
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    c.request("GET", "/")
    return c.getresponse().status
idle = socket.create_connection(("127.0.0.1", port))
assert get() == 200
(tmp / "index.html").write_text("changed")
assert get() == 503
idle.close()
PY
  python3 "$BATS_TEST_TMPDIR/fake_board.py" "$BIN" "$BATS_TEST_TMPDIR"
}

@test "both interactive Mac pages use Standard scheduling" {
  for viewer in mac-dashboard agent-board-web; do
    run grep -A1 '<key>ProcessType</key>' "$REPO_ROOT/launchagents/com.dotfiles.$viewer.plist.tmpl"
    [[ "$output" == *"<string>Standard</string>"* ]]
  done
}

@test "session counts read a committed snapshot during a sync without exposing text" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import json, pathlib, sqlite3, subprocess, sys
path = pathlib.Path(sys.argv[2]) / "copy #1.db"
db = sqlite3.connect(path)
db.execute("pragma journal_mode=wal")
db.execute("create table sessions(started_at, deleted_at, outcome, first_message)")
db.execute("insert into sessions values(datetime('now'), null, 'abandoned', 'fixture')")
db.execute("insert into sessions values(datetime('now','-2 days'), null, 'completed', 'fixture')")
db.execute("insert into sessions values(datetime('now'), 1, 'completed', 'fixture')")
db.commit()
db.execute("insert into sessions values(datetime('now'), null, 'completed', 'pending')")
result = subprocess.run([sys.argv[1], "session-counts", str(path)], capture_output=True, timeout=5)
assert result.returncode == 0, result.returncode
assert not result.stderr
assert json.loads(result.stdout) == {"sessions": 1, "abandoned": 1}
db.rollback()
db.close()
PY
}

@test "missing session snapshot is unknown and never created" {
  run "$BIN" session-counts "$BATS_TEST_TMPDIR/missing.db"
  [ "$status" -eq 1 ]
  [ "$output" = "session counts unavailable" ]
  [ ! -e "$BATS_TEST_TMPDIR/missing.db" ]
}

@test "session triage reads bounded committed helper metadata when the list service is unavailable" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import hashlib, json, os, pathlib, sqlite3, subprocess, sys

binary, folder = sys.argv[1:]
root = pathlib.Path(folder)
path = root / "fixture.db"
db = sqlite3.connect(path)
db.executescript("""
    PRAGMA journal_mode=wal;
    CREATE TABLE sessions(id, agent, started_at, ended_at, is_automated, parent_session_id,
                          user_message_count, termination_status, start_cwd, cwd, deleted_at, first_message);
    CREATE INDEX idx_sessions_search_recency ON sessions(julianday(COALESCE(ended_at, started_at)) DESC, id);
""")
def add(identifier, age, automated=0, parent=None, state="awaiting_user", deleted=None):
    db.execute("""
        INSERT INTO sessions VALUES (?, 'codex', datetime('now', ?), NULL, ?, ?, 1, ?,
                                     '/example/private-worktree', '/example/another', ?, 'fixture transcript')
    """, (identifier, age, automated, parent, state, deleted))

def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()

def triage(target=path, extra_env=None):
    return subprocess.run([binary, "session-triage", str(target)], env=extra_env,
                          capture_output=True, text=True, timeout=5)

add("fixture recent", "-2 minutes", 1, "fixture parent")
add("fixture pending", "-20 minutes", state="tool_call_pending")
add("fixture waiting", "-25 minutes")
add("fixture deleted", "-1 minute", deleted=1)
add("fixture too old", "-3 hours")
db.commit()
add("fixture uncommitted", "-3 minutes")

# The command has no dependency on the service or its client.
client = root / "agentsview"
client.write_text("#!/bin/sh\nexit 69\n")
client.chmod(0o700)
env = {**os.environ, "PATH": f"{root}{os.pathsep}{os.environ['PATH']}"}
assert subprocess.run([str(client), "session", "list"], env=env, timeout=2).returncode == 69
result = triage(extra_env=env)
assert result.returncode == 0 and not result.stderr, (result.returncode, result.stderr)
data = json.loads(result.stdout)
assert data["source"] == "agentsview_sqlite" and data["status"] == "partial"
assert data["freshness"] == "recent" and not data["truncated"]
assert data["scope"] == {"activity_hours": 2, "limit": 100, "quiet_minutes": 15}
recent, pending, waiting = data["sessions"]
assert recent["session_ref"] == digest("fixture recent")
assert recent["worktree_ref"] == digest("/example/private-worktree")
assert recent["agent"] == "codex" and recent["automated"] and recent["child"] and recent["user_messages"] == 1
assert recent["last_activity"].endswith("Z")
assert not recent["stalled_candidate"] and pending["stalled_candidate"] and not waiting["stalled_candidate"]
assert "fixture" not in result.stdout and "/example/" not in result.stdout
db.rollback()

db.execute("DELETE FROM sessions WHERE id = 'fixture recent'")
db.commit()
data = json.loads(triage().stdout)
assert data["status"] == "partial" and data["freshness"] == "stale"
for i in range(101):
    add(f"extra {i}", "-1 minute")
db.commit()
data = json.loads(triage().stdout)
assert data["truncated"] and len(data["sessions"]) == 100
db.execute("DELETE FROM sessions")
db.commit()
data = json.loads(triage().stdout)
assert data["status"] == "partial" and data["freshness"] == "empty" and data["sessions"] == []

missing = root / "missing.db"
result = triage(missing)
assert result.returncode == 1 and not result.stderr and not missing.exists()
data = json.loads(result.stdout)
assert data["status"] == "unavailable" and data["freshness"] == "unknown" and "sessions" not in data
db.execute("DROP INDEX idx_sessions_search_recency")
db.commit()
result = triage()
assert result.returncode == 1 and json.loads(result.stdout)["status"] == "unavailable"
db.close()
PY
}

@test "day triage returns a stable committed window at realistic volume" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
from datetime import datetime, timedelta, timezone
import hashlib, json, pathlib, sqlite3, subprocess, sys

binary, folder = sys.argv[1:]
path = pathlib.Path(folder) / "fixture.db"
db = sqlite3.connect(path)
db.executescript("""
    PRAGMA journal_mode=wal;
    CREATE TABLE sessions(id TEXT PRIMARY KEY, agent, started_at, ended_at, is_automated, parent_session_id,
                          user_message_count, termination_status, start_cwd, cwd, deleted_at, first_message);
    CREATE INDEX idx_sessions_search_recency ON sessions(julianday(COALESCE(ended_at, started_at)) DESC, id);
""")
now = datetime.now(timezone.utc).replace(microsecond=0).isoformat()

def add(identifier, age, state="awaiting_user", deleted=None):
    db.execute("""
        INSERT INTO sessions VALUES (?, 'codex', datetime(?, '-30 hours'), datetime(?, ?),
            1, 'fixture parent', 1, ?, '/example/private-worktree', NULL, ?, 'fixture transcript')
    """, (identifier, now, now, age, state, deleted))

def read(*args, expected=0, target=path):
    result = subprocess.run([binary, "session-triage", *args, str(target)], capture_output=True, timeout=5)
    assert result.returncode == expected, result.returncode
    assert not result.stderr and b"fixture" not in result.stdout and b"/example/" not in result.stdout
    return json.loads(result.stdout)

def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()

# 773 rows with tied times, a quiet helper and a row near the far end of the window.
ids = [f"fixture session {i:04d}" for i in range(771)]
for identifier in reversed(ids):
    add(identifier, "-5 minutes")
add("fixture quiet", "-4 hours", "tool_call_pending")
add("fixture oldest", "-23 hours")
add("fixture too old", "-25 hours")
add("fixture future", "+2 hours")
add("fixture deleted", "-1 minute", deleted=1)
db.commit()
add("fixture uncommitted", "-6 minutes")

for _ in range(2):
    day = read("--day")
    assert (day["source"], day["status"], day["freshness"]) == ("agentsview_sqlite", "partial", "recent")
    assert day["scope"] == {"activity_hours": 24, "limit": 2048, "quiet_minutes": 180}
    assert day["truncated"] is False
    start, end = (datetime.fromisoformat(day["window"][key].replace("Z", "+00:00")) for key in ("start", "end"))
    assert end - start == timedelta(hours=24)
    rows = day["sessions"]
    assert [row["session_ref"] for row in rows] == [digest(i) for i in ids + ["fixture quiet", "fixture oldest"]]
    quiet = rows[-2]
    assert quiet["automated"] and quiet["child"] and quiet["user_messages"] == 1
    assert quiet["stalled_candidate"] and quiet["quiet_seconds"] >= 3 * 3600
    assert sum(row["stalled_candidate"] for row in rows) == 1
short = read()
assert len(short["sessions"]) == 100 and short["truncated"] is True and "window" not in short
db.rollback()

db.execute("DELETE FROM sessions WHERE ended_at > datetime('now', '-15 minutes')")
db.commit()
stale = read("--day")
assert stale["status"] == "partial" and stale["freshness"] == "stale" and len(stale["sessions"]) == 2
for i in range(2048):
    add(f"fixture extra {i:04d}", "-1 minute")
db.commit()
capped = read("--day")
assert capped["status"] == "partial" and capped["truncated"]
assert [row["session_ref"] for row in capped["sessions"]] == [digest(f"fixture extra {i:04d}") for i in range(2048)]

missing = path.with_name("missing.db")
unknown = read("--day", expected=1, target=missing)
assert not missing.exists() and "sessions" not in unknown
assert unknown["status"] == "unavailable" and unknown["freshness"] == "unknown"
assert unknown["scope"]["activity_hours"] == 24 and unknown["window"] is None
db.close()
PY
}

@test "day triage displays exact window precision and the exact freshness boundary" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
from datetime import datetime, timedelta, timezone
import importlib.machinery, pathlib, sqlite3, sys
from unittest.mock import patch

m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
path = pathlib.Path(sys.argv[2]) / "fixture.db"
db = sqlite3.connect(path)
db.executescript("""
    PRAGMA journal_mode=wal;
    CREATE TABLE sessions(id TEXT PRIMARY KEY, agent, started_at, ended_at, is_automated, parent_session_id,
                          user_message_count, termination_status, start_cwd, cwd, deleted_at);
    CREATE INDEX idx_sessions_search_recency ON sessions(julianday(COALESCE(ended_at, started_at)) DESC, id);
""")
now = datetime(2026, 1, 2, 1, 2, 3, 123000, tzinfo=timezone.utc)
def add(identifier, age):
    db.execute("INSERT INTO sessions VALUES (?, 'codex', ?, NULL, 0, NULL, 1, NULL, NULL, NULL, NULL)",
               (identifier, (now - age).isoformat()))

add("outside", timedelta(hours=24, milliseconds=1))
add("boundary", timedelta(hours=24))
add("exact freshness threshold", timedelta(minutes=15))
db.commit()
with patch.object(m, "datetime", wraps=datetime) as clock:
    clock.now.return_value = now
    day = m.session_triage(path, day=True)
    short = m.session_triage(path)
    add("inside freshness threshold", timedelta(minutes=15) - timedelta(milliseconds=1))
    db.commit()
    recent = m.session_triage(path, day=True)
db.close()

assert len(day["sessions"]) == 2
check = (day["sessions"][-1]["last_activity"], day["sessions"][0]["quiet_seconds"], day["freshness"],
         short["sessions"][0]["quiet_seconds"], short["freshness"], recent["freshness"])
assert check == (day["window"]["start"], 900, "stale", 900, "stale", "recent"), check
PY
}

_session_failure() {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" "$1" "${2:-session-counts}" "${3:-}" <<'PY'
import json, os, pathlib, sqlite3, subprocess, sys, time

binary, folder, case, command, flag = sys.argv[1:]
root = pathlib.Path(folder)
path = root / "fixture.db"
db = sqlite3.connect(path)
db.execute("pragma journal_mode=wal")
columns = "other" if case == "schema" else "started_at, deleted_at, outcome"
db.execute(f"create table sessions({columns})")
db.commit()
env = os.environ.copy()
if case in ("-wal", "-shm"):
    # Closing the only writer checkpoints the fixture. Keep one sidecar.
    db.close()
    other = "-shm" if case == "-wal" else "-wal"
    pathlib.Path(str(path) + other).touch()
elif case == "open":
    db.close()
    path = root / "directory"
    path.mkdir()
    for suffix in ("-wal", "-shm"):
        pathlib.Path(str(path) + suffix).touch()
elif case == "stall":
    # Block inside connect, before SQLite can invoke a progress callback.
    (root / "sitecustomize.py").write_text("""
import os, sqlite3, time
def stalled(*args, **kwargs):
    with open(os.environ['READER_PID'], 'w') as f:
        f.write(str(os.getpid()))
    time.sleep(30)
sqlite3.connect = stalled
""")
    env.update(PYTHONPATH=folder, READER_PID=str(root / "pid"))
else:
    assert all(pathlib.Path(str(path) + suffix).exists() for suffix in ("-wal", "-shm"))
start = time.monotonic()
args = [flag] if flag else []
result = subprocess.run([binary, command, *args, str(path)], env=env,
                        capture_output=True, timeout=6)
assert time.monotonic() - start < 5
assert result.returncode == 1, result.returncode
if command == "session-triage":
    assert not result.stderr
    data = json.loads(result.stdout)
    assert data["status"] == "unavailable" and data["freshness"] == "unknown" and "sessions" not in data
    if flag == "--day":
        assert data["scope"]["activity_hours"] == 24 and data["window"] is None
else:
    assert result.stdout == b""
    assert result.stderr == b"session counts unavailable\n"
if case in ("-wal", "-shm"):
    assert not pathlib.Path(str(path) + case).exists()
elif case == "stall":
    try:
        os.kill(int((root / "pid").read_text()), 0)
    except ProcessLookupError:
        pass
    else:
        raise AssertionError("reader still running")
db.close()
PY
}

@test "session counts leave a missing WAL absent" {
  _session_failure -wal
}

@test "session counts leave missing shared memory absent" {
  _session_failure -shm
}

@test "session counts hide incompatible schema errors" {
  _session_failure schema
}

@test "session counts kill a stalled database open and report unknown" {
  _session_failure stall
}

@test "session triage kills a stalled database open and reports unknown" {
  _session_failure stall session-triage
}

@test "day triage keeps the deadline even when opening the snapshot stalls" {
  _session_failure stall session-triage --day
}

@test "session counts hide open failures even with both sidecars present" {
  _session_failure open
}

@test "the board viewer runs with the board command's Python on the launch path" {
  printf '#!/bin/sh\nprintf "interpreter %%s %%s\\n" "$1" "$2"\n' > "$BATS_TEST_TMPDIR/python3"
  chmod +x "$BATS_TEST_TMPDIR/python3"
  PATH="$BATS_TEST_TMPDIR:$PATH" run "$REPO_ROOT/launchagents/bin/dotfiles-agent-board-web" /bin/echo board
  [ "$output" = "interpreter /bin/echo board" ]
}

@test "a busy board topic pages through matching posts and keeps a linked post on refresh" {
  node - "$REPO_ROOT/lib/board-page.js" <<'JS'
const assert = require('node:assert/strict');
const page = require(process.argv[2]);
const rows = Array.from({length: 1001}, (_, i) => ({id: String(2*i+1)}));
const latest = page(rows, '');
assert.equal(latest.items.length, 15);
assert.equal(latest.items[0].id, '2001');
assert.ok(latest.nav('3').includes('1–15 of 1001'));
const middle = page(rows, latest.older);
assert.deepEqual(page(rows, '', middle.newer).items, latest.items);
const burst = [...rows, {id:'2003'}];
const refreshed = page(burst, latest.items[0].id);
const extra = page(burst, '', refreshed.newer);
assert.deepEqual(extra.items, [{id:'2003'}]);
assert.deepEqual(page(burst, extra.older).items, latest.items);
assert.ok(refreshed.nav('3').includes('?from=2003'));
assert.deepEqual(page([...rows, {id:'2003'}], latest.older).items, middle.items);
let result = [], current = latest;
while (current.items.length) {
  assert.ok(current.items.length <= 15 && result.length < rows.length);
  result.push(...current.items);
  if (!current.older) break;
  current = page(rows, current.older);
}
assert.deepEqual(result, [...rows].reverse());
assert.equal(rows[0].id, '1');
assert.equal(page(rows, '35').items[0].id, '35');
assert.deepEqual(page(rows, 'missing').items, latest.items);
assert.deepEqual(page([], '').items, []);
assert.equal(latest.canMark({entries:rows}, 0), false);
assert.equal(middle.canMark({entries:rows}, Number(middle.older)), true);
assert.equal(middle.canMark({entries:rows}, 2001), false);
assert.equal(latest.canMark({entries:[...rows, {id:'2003'}]}, 1999), false);
assert.ok(middle.nav('3').includes('#/thread/3?e=' + middle.older));
JS
}

@test "the local viewer serves a paged client from verified bytes and a cold read-only database" {
  _fake_board
  cat - >> "$BATS_TEST_TMPDIR/fake_board.py" <<'PY'
import http.client, socket, sqlite3, subprocess, threading
db = tmp / "cold.db"
writer = sqlite3.connect(db)
writer.execute("PRAGMA journal_mode=WAL")
writer.execute("CREATE TABLE posts AS SELECT 31 AS n")
writer.commit()
writer.close()
# Only the renderer markers come from the pinned contract.
client = tmp / "app.js"
client.write_text("""
const location = {hash:'#/thread/3'};
const panel = {scrollTop:42, scrollHeight:1500};
const $ = () => panel;
function render(navigated = false) {
    return openAcks().filter(filtersMatch).sort((a, b) => Number(a.id) - Number(b.id));
}
const openAcks = () => [{id:'9'}, {id:'12'}, {id:'1'}];
const filtersMatch = () => true;
const marks = [];
const markSeen = thread => marks.push(thread.entries.map(entry => entry.id));
let highlighted;
const document = {getElementById: id => ({classList:{add: () => {highlighted = id;}}})};
function renderThread(entries, r = {}, seen = 0) {
    const thread = {id:'3', entries}, q = '';
    const redirect = [];
    let html = `</header><div class="entries">`;
    const keepScroll = false;
    let dividerShown = false;
    for (const entry of entries) {
      if (!dividerShown && seen && Number(entry.id) > seen && !q) { html += '<div class="new-divider">New</div>'; dividerShown = true; }
      html += '<article>' + entry.id + '</article>';
    }
    if (keepScroll) panel.scrollTop = 42;
    else if (r.entry) { const el = document.getElementById('e' + r.entry); if (el) { el.scrollIntoView({ block: 'center' }); el.classList.add('flash'); } }
    else if (dividerShown) panel.querySelector('.new-divider').scrollIntoView({ block: 'start' });
    else panel.scrollTop = panel.scrollHeight;
    markSeen(thread);
    return html;
}
""")
m.BOARD_WEB_SHA["app.js"] = sha("app.js")
with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
module, board = m.board_server(str(tmp), port)
class Handler(module.Page):
    def do_GET(self):
        if self.path == "/api/board":
            return self.reply(200, str(board.snapshot()).encode(), "application/json")
        self.reply(200, client.read_bytes(), "text/javascript")
    def reply(self, status, payload, content_type):
        self.send_response(status)
        self.end_headers()
        self.wfile.write(payload)
server = module.HTTPServer(("127.0.0.1", port), Handler)
threading.Thread(target=server.serve_forever, daemon=True).start()
def fetch(path="/assets/app.js"):
    conn = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
    conn.request("GET", path)
    resp = conn.getresponse()
    return resp.status, resp.read()
status, count = fetch("/api/board")
assert status == 200
n = int(count)
status, script = fetch()
assert status == 200
script += f"console.log(renderThread(Array.from({{length:{n}}}, (_,i) => ({{id:String(i+1)}}))));".encode()
script += b"""
const assert = require("node:assert/strict");
assert.equal(panel.scrollTop, 0);
panel.scrollTop = 42;
assert.deepEqual(render(false).map(e => e.id), ['12','9','1']);
assert.equal(panel.scrollTop, 42);
render(true);
const linked = renderThread([{id:'1'}, {id:'2'}, {id:'3'}, {id:'4'}], {entry:'3'}, 1);
assert.equal(panel.scrollTop, 0);
assert.equal(highlighted, 'e3');
assert.deepEqual(marks, [['3','2','1']]);
assert.ok(linked.endsWith('<article>3</article><article>2</article><div class="new-divider">Previously seen</div><article>1</article>'));
"""
html = subprocess.check_output(["node"], input=script)
assert b"?e=16" in html
assert html.split(b'<div class="entries">')[1].strip() == b"".join(
    f"<article>{i}</article>".encode() for i in range(31, 16, -1))
client.write_text("changed")
assert fetch()[0] == 503
server.shutdown()
PY
  "$REPO_ROOT/launchagents/bin/dotfiles-agent-board-web" "$BATS_TEST_TMPDIR/fake_board.py" "$BIN" "$BATS_TEST_TMPDIR"
}

@test "the Friction Log choice is seen under a quoted table name (#1777)" {
  python3 - "$BIN" "$BATS_TEST_TMPDIR" <<'PY'
import importlib.machinery, os, sys
m = importlib.machinery.SourceFileLoader("dash", sys.argv[1]).load_module()
os.environ["AGENTSVIEW_DATA_DIR"] = sys.argv[2]
path = sys.argv[2] + "/config.toml"
def after(text):
    with open(path, "w") as f:
        f.write(text)
    m.enable_friction_log()
    with open(path) as f:
        return f.read()

for chosen in ('["friction"]\nenabled = false\n', "['friction']\nenabled = false\n",
               '[ "friction" ]\nenabled = false\n', '["friction".x]\nauto_file = false\n',
               '[friction.x]\nauto_file = false\n', '"friction".enabled = false\n'):
    assert after(chosen) == chosen, chosen

# A comment or a longer quoted name is no choice.
for none in ('# friction\n', '# ["friction"]\n', '["friction-x"]\n'):
    assert after(none) == none + "\n[friction]\nenabled = true\n", none
PY
}

@test "background services CLI and page share a sanitized read-only snapshot" {
  python3 -B "$REPO_ROOT/tests/fixtures/mac-dashboard-background.py" "$BIN" "$BATS_TEST_TMPDIR"
}

@test "background services shows the receipt completion time after the start" {
  python3 -B "$REPO_ROOT/tests/fixtures/mac-dashboard-background.py" "$BIN" "$BATS_TEST_TMPDIR" success
}

@test "background services leaves missing and invalid profiles unknown without probing launchd" {
  python3 -B "$REPO_ROOT/tests/fixtures/mac-dashboard-background.py" "$BIN" "$BATS_TEST_TMPDIR" profile
}

@test "background services use the applied config instead of a stale personal default" {
  python3 -B "$REPO_ROOT/tests/fixtures/mac-dashboard-background.py" "$BIN" "$BATS_TEST_TMPDIR" applied-profile
}
