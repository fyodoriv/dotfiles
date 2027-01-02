"""Exercise the real handler and CLI with synthetic launchd and receipt data."""

import hashlib
import importlib.machinery
import json
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import threading
import urllib.request

binary, temp = Path(sys.argv[1]).resolve(), Path(sys.argv[2])
case = sys.argv[3] if len(sys.argv) > 3 else ""
now = 1_760_000_000
home = temp / "home"
tools = temp / "tools"
agents = home / "Library/LaunchAgents"
state_root = home / "synthetic & state"
state = state_root / "dotfiles/maintenance"
for folder in (tools, agents, state):
    folder.mkdir(parents=True)
state.joinpath("receipt.json").write_text(json.dumps({
    "attempted": now - 691200,
    "successful": now - 700000,
    "next_eligible": now - 86400,
    "status": "failed",
    "private_field": "/example/private-receipt",
}))
agents.joinpath("com.dotfiles.telemetry.plist").write_text("/example/private-argument")
agents.joinpath("com.dotfiles.agent-keepawake.plist").write_text("/example/private-manager")
trap = temp / "write-trap"
probe_trap = temp / "probe-trap"
os.environ.update(HOME=str(home), XDG_STATE_HOME=str(state_root),
                  XDG_CONFIG_HOME=str(home / ".config"), DOTFILES_LAUNCHCTL=str(tools / "launchctl"),
                  PATH=str(tools) + os.pathsep + os.environ["PATH"], WRITE_TRAP=str(trap),
                  PROBE_TRAP=str(probe_trap))
launchctl = tools / "launchctl"
launchctl.write_text("""#!/bin/bash
[ "${FIXTURE_STATE:-}" != forbidden ] || { touch "$PROBE_TRAP"; exit 1; }
case "$1" in
  list)
    [ "${FIXTURE_STATE:-}" != unavailable ] || exit 1
    printf '%s\n' $'PID\tStatus\tLabel' $'42\t0\tcom.dotfiles.claude-remote-control' \\
      $'-\t0\tcom.dotfiles.telemetry' $'7\t0\tcom.vendor.private-placeholder'
    ;;
  print-disabled)
    if [ "${FIXTURE_STATE:-}" = unavailable ]; then printf 'Unexpected output\n'; exit 0; fi
    printf '%s\n' 'disabled services = {' ' "com.dotfiles.claude-remote-control" => disabled' '}'
    ;;
  *) printf '%s\n' "$1" >> "$WRITE_TRAP"; exit 99 ;;
esac
""")
launchctl.chmod(0o755)

def files():
    return {path.relative_to(home): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in home.rglob("*") if path.is_file()}

def cli():
    return json.loads(subprocess.check_output(
        [sys.executable, "-B", str(binary), "json", "--background-services"], text=True,
        env={**os.environ, "XDG_STATE_HOME": str(home / "unrelated shell state")}))

source = binary.parent.parent
config = home / "chezmoi.yaml"
personal = (
    "data:\n  dotfiles_dir: apps/dotfiles\n  profile: core\n"
    "  is_enterprise: false\n  owner_machine: true\n  git_maintenance: false\n"
)
enterprise = personal.replace("is_enterprise: false", "is_enterprise: true")
config.write_text(personal)
if case == "applied-profile":
    default_config = home / ".config/chezmoi/chezmoi.yaml"
    default_config.parent.mkdir(parents=True)
    default_config.write_text(personal)
    # The applied config has both a distinct XDG root and a custom filename.
    applied_root = home / "applied & config"
    applied_root.mkdir()
    os.environ["XDG_CONFIG_HOME"] = str(applied_root)
    config = applied_root / "explicit & active.yaml"
    config.write_text(enterprise)
template = source / "launchagents/com.dotfiles.mac-dashboard.plist.tmpl"
rendered = subprocess.check_output(
    ["chezmoi", "execute-template", "--config", str(config), "--source", str(source)],
    input=template.read_bytes(), timeout=15,
)
assert plistlib.loads(rendered)["EnvironmentVariables"]["XDG_STATE_HOME"] == str(state_root)
installed_plist = agents / "com.dotfiles.mac-dashboard.plist"
installed_plist.write_bytes(rendered)
os.environ.pop("XDG_CONFIG_HOME")

# A refresh must read the applied file without running chezmoi or its hooks.
chezmoi_trap = tools / "chezmoi"
chezmoi_trap.write_text('#!/bin/bash\ntouch "$WRITE_TRAP"\nexit 1\n')
chezmoi_trap.chmod(0o755)

if case == "profile":
    os.environ["FIXTURE_STATE"] = "forbidden"
    for tier in ("", "  profile: invalid\n", "  profile: core!\n"):
        config.write_text(personal.replace("  profile: core\n", tier))
        snapshot = cli()
        assert not probe_trap.exists(), "unverified profile probed launchd"
        assert snapshot["status"] == "unknown" and snapshot["services"] == [], snapshot
    assert not trap.exists(), "refresh invoked chezmoi"
    sys.exit(0)

if case == "success":
    started = now - 200
    state.joinpath("receipt.json").write_text(json.dumps({
        "attempted": started, "successful": started + 4, "next_eligible": started + 604800,
        "status": "succeeded",
    }))
    weekly = next(row for row in cli()["services"] if row["name"] == "Weekly work-session maintenance")
    assert weekly["last_run"] == started and weekly["last_success"] == started + 4, weekly
    assert weekly["last_result"] == "Succeeded", weekly
    assert not trap.exists(), "refresh invoked chezmoi"
    sys.exit(0)

before = files()
dash = importlib.machinery.SourceFileLoader("dash", str(binary)).load_module()
browser_proof = os.environ.get("MAC_DASHBOARD_PROOF_DIR")
dash.snapshot = lambda: {
    "cores": 8, "oslo": [0.4, 0.6, 0.8], "errors": [],
    "native": {
        "cpu": {"busy_percent": 11, "source": "iostat"},
        "ram": {"free_bytes": 4 * 1024**3, "source": "vm_stat"},
        "disk": {"available_bytes": 133 * 1024**3, "source": "df"},
    },
}

class FixtureHandler(dash.Handler):
    def do_GET(self):
        if browser_proof and self.path == "/baseline":
            page = Path(os.environ["MAC_DASHBOARD_BASE_PAGE"]).read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.end_headers()
            self.wfile.write(page)
        else:
            super().do_GET()

with dash.ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler) as server:
    dash.PORT = server.server_port
    base = f"http://127.0.0.1:{dash.PORT}"
    thread = threading.Thread(target=server.serve_forever)
    thread.start()
    try:
        if case == "applied-profile":
            profiles = (
                ("off", config.read_text(), rendered),
                ("unknown", None, rendered),
                ("unknown", enterprise + "  is_enterprise: false\n", rendered),
                ("unknown", enterprise + "---\n" + personal, rendered),
                ("available", personal, rendered),
                ("unknown", personal, b"invalid plist"),
                ("unknown", personal, None),
            )
            for status, settings, plist in profiles:
                for path, content in ((config, settings.encode() if settings else None),
                                      (installed_plist, plist)):
                    if content is None:
                        path.unlink(missing_ok=True)
                    else:
                        path.write_bytes(content)
                os.environ["FIXTURE_STATE"] = "" if status == "available" else "forbidden"
                baseline = files()
                for _ in range(2):
                    with urllib.request.urlopen(base + "/background-services", timeout=15) as response:
                        page = json.load(response)
                    direct = cli()
                    assert not probe_trap.exists(), "stale default profile probed launchd"
                    for view in (page, direct):
                        assert view["status"] == status, view
                        assert bool(view["services"]) == (status == "available"), view
                        assert "explicit & active" not in json.dumps(view), "profile path in response"
                    page.pop("observed_at")
                    direct.pop("observed_at")
                    assert page == direct, "page and CLI used different profiles"
                assert files() == baseline, "policy refresh changed the scratch home"
            assert not trap.exists(), "refresh called a corrective launchctl verb"
            print("Applied profile: CLI and HTTP agree with zero probes for enterprise or ambiguous policy")
            sys.exit(0)
        for _ in range(2):
            try:
                with urllib.request.urlopen(base + "/background-services", timeout=15) as response:
                    payload = json.load(response)
            except urllib.error.HTTPError as error:
                raise AssertionError(f"expected background services HTTP 200, got {error.code}") from error
            direct = cli()
            payload.pop("observed_at")
            direct.pop("observed_at")
            assert payload == direct, "page and CLI evidence diverged"
            rows = payload["services"]
            assert rows[0]["name"] == "Claude Remote Control", rows[0]
            assert rows[0]["disabled"] is True and rows[0]["running"] is True
            assert rows[0]["loaded"] is True and rows[0]["installed"] is False
            assert rows[0]["attention"] == "Disabled but running"
            assert any(row["attention"] == "Retired and absent" and row["loaded"] is False
                       and row["installed"] is False for row in rows)
            assert any(row["installed"] is True and row["loaded"] is False
                       and row["attention"] == "Retired but present" for row in rows)
            weekly = next(row for row in rows if row["name"] == "Weekly work-session maintenance")
            for field, expected in {
                "last_run": now - 691200, "last_success": now - 700000,
                "next_eligible": now - 86400, "last_result": "Failed", "freshness": "Stale",
            }.items():
                assert weekly[field] == expected, weekly
            assert "private-" not in json.dumps(payload), "private input in response"
        if browser_proof:
            browser_home = temp / "browser-home"
            browser_home.mkdir()
            subprocess.run(
                ["node", str(Path(__file__).with_name("mac-dashboard-background-browser.cjs")),
                 base, base + "/baseline", browser_proof],
                check=True, timeout=75, cwd=temp,
                env={**os.environ, "NODE_PATH": os.environ["DASHBOARD_NODE_PATH"],
                     "HOME": str(browser_home), "XDG_CONFIG_HOME": str(browser_home / ".config"),
                     "XDG_STATE_HOME": str(browser_home / ".local/state")},
            )
        os.environ["FIXTURE_STATE"] = "unavailable"
        row = next(row for row in cli()["services"] if row["name"] == "Claude Remote Control")
        assert all(row[key] is None for key in ("loaded", "running", "disabled")), row
        # A JSON value outside the receipt schema must never become a date or result.
        receipt_file = state / "receipt.json"
        original_receipt = receipt_file.read_bytes()
        try:
            receipt_file.write_text('{"attempted":true,"successful":0,"next_eligible":604801,"status":"failed"}')
            weekly = next(row for row in cli()["services"] if row["name"] == "Weekly work-session maintenance")
            assert weekly["last_run"] is None and weekly["last_result"] == "Unknown", weekly
        finally:
            receipt_file.write_bytes(original_receipt)
        os.environ["FIXTURE_STATE"] = "forbidden"
        try:
            config.write_text(enterprise)
            gated = cli()
            assert gated["status"] == "off" and gated["services"] == [], gated
            config.write_text(personal.replace("  is_enterprise: false\n", ""))
            unknown = cli()
            assert unknown["status"] == "unknown" and unknown["services"] == [], unknown
        finally:
            config.write_text(personal)
        assert not probe_trap.exists(), "a closed profile probed launchd"
    finally:
        server.shutdown()
        thread.join()
assert files() == before, "refresh changed the scratch home"
assert not trap.exists(), "refresh called a corrective launchctl verb"
print("Background services: two matching CLI/HTTP snapshots, zero writes, zero private fixture values")
