"""Read the public background-job catalog and local evidence for one snapshot."""

import json
import os
import plistlib
import re
import stat
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from xml.parsers.expat import ExpatError


LIB = Path(__file__).resolve().parent
WEEK = 7 * 24 * 60 * 60
UNKNOWN = "Unknown"
# Only known labels get rows. These descriptions are source metadata, never
# contents of a user's plist, environment, launchd logs or command lines.
DOTFILES = {
    "dotfiles-sync": ("Dotfiles sync", "At load and every 30 min", "Updates and reapplies the checkout", "auto_sync", "Keep the applied Mac configuration current"),
    "tooling-sync": ("Tooling sync", "At load and every hour", "Fetches and fast-forwards a clean AgentBrew checkout", "auto_sync", "Keep AgentBrew current"),
    "dotfiles-upgrade": ("Tool upgrades", "Sunday at 09:00 local", "Upgrades installed tools", "auto_upgrade", "Keep developer tools current"),
    "morning": ("Morning briefing", "Configured local time", "Prepares a morning report", "morning_schedule", "Summarize the start of the day"),
    "telemetry": ("Telemetry", "At load and every 15 min", "Can send opted-in usage totals", "Telemetry consent", "Measure tooling use"),
    "agent-history": ("Agent history packing", "Daily check at 04:30 local", "Packs indexed session history weekly", "agent_history_days", "Limit the size of local agent history"),
    "agent-scratch-prune": ("Agent scratch pruning", "Every 6 hours", "Can delete eligible scratch and cache files", "launchagents_off", "Recover space from idle agent work"),
    "capslock-control": ("Caps Lock mapping", "At load", "Maps Caps Lock to Control", "capslock_control", "Provide the configured keyboard layout"),
    "gui-path": ("GUI app PATH", "At load", "Sets the PATH inherited by GUI apps", "launchagents_off", "Make shell tools available to GUI apps"),
    "atuin-daemon": ("Atuin daemon", "At load", "Runs the local shell history daemon", "Atuin installation", "Support shell history queries"),
    "rancher-desktop": ("Rancher Desktop integration", "At load", "Applies local Kubernetes settings", "Rancher Desktop installation", "Keep container tooling in the configured mode"),
    "podman-idle-stop": ("Podman idle stop", "Every 10 min", "Can stop the configured idle Podman machine", "podman_idle_machine", "Free resources used by an idle VM"),
    "chrome-dock-guard": ("Chrome Dock guard", "At load and kept alive", "Can bring the owner's Chrome forward", "chrome.dock_guard", "Keep the owner browser accessible"),
    "pmset-drift-watch": ("Power drift watch", "On power settings writes and every 5 min", "Writes a local record of power settings changes", "launchagents_off", "Diagnose changes to power settings"),
    "load-sampler": ("Load sampler", "Every 30 s", "Writes local workload history", "launchagents_off", "Show recent workload trends"),
    "sleepwatcher": ("SleepWatcher", "At load", "Runs local sleep and wake hooks", "keep_awake_tools", "Apply configured sleep and wake behavior"),
    "agent-browser-chrome": ("Agent Chrome", "At load", "Starts a dedicated browser with loopback debugging", "profile", "Provide an isolated browser for agents"),
    "opencode-serve": ("OpenCode server", "At load", "Starts the legacy local OpenCode server when eligible", "local_ai_agents", "Support local OpenCode attach"),
    "mac-dashboard": ("Mac workload viewer", "At load and kept alive", "Serves local workload readings", "dashboards", "Show Mac workload"),
    "agent-board-web": ("Agent board viewer", "At load and kept alive", "Serves the local agent board", "dashboards", "Show local agent messages"),
    "agentsview": ("Agent session viewer", "At load and kept alive", "Indexes and serves local session history", "dashboards", "Show agent session history"),
}
AGENTBREW = {
    "mcp-memory": ("Shared memory service", "At load and kept alive", "Serves the configured shared memory store", "Managed shared memory", "Change the managed memory setting in AgentBrew.", "Make shared memory available to clients"),
    "mcp-memory-maintain": ("Shared memory maintenance", "Daily at 03:15 local", "Maintains memory and checks recovery backups", "Managed shared memory schedule", "Review the maintenance schedule in AgentBrew.", "Keep shared memory recoverable"),
    "check": ("AgentBrew drift repair", "At load and every 30 min", "Can repair configuration drift", "AgentBrew auto-sync", "Use agentbrew auto-sync uninstall to turn off automatic repair.", "Heal drift between sessions"),
    "ollama": ("Managed Ollama", "At load and kept alive", "Keeps a local model server running", "Local model provider setup", "Use AgentBrew local setup to select the startup owner.", "Keep local models available"),
}
# Policies dependent on installation, separate consent or a tool's own config
# can report a saved opt-out. Approval remains unknown without all prerequisites.
DEFAULT_ON = {"agent-scratch-prune", "gui-path", "pmset-drift-watch", "load-sampler"}
RETIRE_GUIDE = "Review LaunchAgents in the Dotfiles documentation."
AGENTBREW_RETIRE_GUIDE = "Review macOS background jobs in the AgentBrew documentation."


def output(*args, input_text=None):
    try:
        return subprocess.run(
            args, check=True, timeout=3, input=input_text,
            stdin=subprocess.DEVNULL if input_text is None else None,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", errors="replace",
        ).stdout
    except (OSError, subprocess.SubprocessError):
        return None


def read_regular(path, limit):
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(descriptor, "rb") as file:
            info = os.fstat(file.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > limit:
                return b""
            contents = file.read(limit + 1)
            return contents if len(contents) <= limit else b""
    except (OSError, ValueError):
        return b""


def dashboard_environment(home):
    path = home / "Library/LaunchAgents/com.dotfiles.mac-dashboard.plist"
    try:
        data = plistlib.loads(read_regular(path, 64 * 1024))
    except (plistlib.InvalidFileException, ExpatError, ValueError, OverflowError, RecursionError):
        return {}
    if not isinstance(data, dict) or data.get("Label") != "com.dotfiles.mac-dashboard":
        return {}
    environment = data.get("EnvironmentVariables")
    return environment if isinstance(environment, dict) else {}


def policy(environment):
    binding = environment.get("CHEZMOI_CONFIG_FILE")
    if not isinstance(binding, str) or not Path(binding).is_absolute():
        return {}
    path = Path(binding)
    formats = {".yaml": "yaml", ".yml": "yaml", ".toml": "toml", ".json": "json"}
    file_format = formats.get(path.suffix.lower())
    contents = read_regular(path, 256 * 1024)
    if not file_format or not contents:
        return {}
    # Read the config data without running chezmoi, which can execute hooks.
    # Keep entries as a list so conflicting policy keys can be rejected.
    query = (
        '. as $doc ireduce ([]; . + [$doc]) | select(length == 1) | .[0] | '
        'to_entries | map(select(.key == "data")) | select(length == 1) | '
        '.[0].value | select(tag == "!!map") | to_entries | '
        'map(select(.key | test("^(profile|is_enterprise|owner_machine|launchagents_off|'
        'git_maintenance|auto_sync|auto_upgrade|morning_schedule|capslock_control|'
        'agent_history_days|podman_idle_machine|keep_awake_tools|local_ai_agents|dashboards)$")))'
    )
    try:
        raw = output("yq", "eval-all", "-p", file_format, "-o", "json", "-M", query, "-",
                     input_text=contents.decode("utf-8"))
        entries = json.loads(raw or "null")
    except (ValueError, RecursionError):
        return {}
    if not isinstance(entries, list):
        return {}
    settings = {}
    for entry in entries:
        key = entry["key"]
        if not isinstance(key, str) or key in settings:
            return {}
        settings[key] = entry["value"]
    return settings


def retired_labels():
    raw = output(
        "/bin/bash", "-c",
        'source "$1/launchagent-preferences.sh" && launchagent_retired_labels',
        "bash", str(LIB),
    )
    return (raw or "").splitlines()


def loaded_jobs(raw):
    lines = raw.splitlines() if raw is not None else []
    if not lines or lines[0].split() != ["PID", "Status", "Label"]:
        return None
    jobs = {}
    for line in lines[1:]:
        match = re.fullmatch(r"\s*(-|[1-9][0-9]{0,9})\s+(-?[0-9]{1,10})\s+(\S+)\s*", line)
        if not match or match[3] in jobs:
            return None
        jobs[match[3]] = (match[1] != "-", int(match[2]))
    return jobs


def disabled_jobs(raw):
    lines = [line.strip() for line in (raw or "").splitlines() if line.strip()]
    if len(lines) < 2 or lines[0] != "disabled services = {" or lines[-1] != "}":
        return None
    jobs = {}
    for line in lines[1:-1]:
        match = re.fullmatch(r'"([^"]+)"\s*=>\s*(disabled|enabled|true|false)', line)
        if not match or match[1] in jobs:
            return None
        jobs[match[1]] = match[2] in ("disabled", "true")
    return jobs


def installed(home, label):
    try:
        (home / "Library/LaunchAgents" / (label + ".plist")).lstat()
        return True
    except FileNotFoundError:
        return False
    except OSError:
        return None


def row(name, project, owner, trigger, approved, effects, setting, reversal, purpose=UNKNOWN):
    return {
        "name": name, "project": project, "purpose": purpose, "owner": owner,
        "trigger": trigger, "approved_mode": approved, "side_effects": effects,
        "installed": None, "disabled": None, "loaded": None, "running": None,
        "freshness": UNKNOWN, "last_result": UNKNOWN, "last_run": None,
        "last_success": None, "next_eligible": None, "setting": setting, "reversal": reversal,
    }


def observe(entry, label, home, loaded, disabled):
    entry["installed"] = installed(home, label)
    if disabled is not None:
        entry["disabled"] = disabled.get(label, False)
    if loaded is not None:
        entry["loaded"] = label in loaded
        entry["running"], status = loaded.get(label, (False, None))
        if status is not None and not entry["running"]:
            entry["last_result"] = f"Exit status {status}"
    entry["freshness"] = "Current observation" if loaded is not None else UNKNOWN


def dotfiles_mode(short, setting, settings):
    opted_out = settings.get("launchagents_off")
    if isinstance(opted_out, list) and short in opted_out:
        return "Off"
    value = settings.get(setting)
    if short in DEFAULT_ON:
        return "Automatic"
    if short == "capslock-control" and value is None:
        value = settings.get("owner_machine")
    if short == "agent-history":
        days = settings.get(setting, 7 if settings.get("owner_machine") is True else 0)
        if type(days) is int:
            return "Automatic" if 7 <= days <= 365 else "Off"
    if short == "agent-browser-chrome":
        return {"core": "Off", "full": "Automatic"}.get(settings.get("profile"), UNKNOWN)
    if short == "morning" and settings.get("profile") == "core":
        return "Off"
    if short == "podman-idle-stop" and not settings.get(setting):
        return "Off"
    if value is False:
        return "Off"
    if value is True and short in {
        "capslock-control", "dotfiles-sync", "tooling-sync", "dotfiles-upgrade",
        "mac-dashboard", "agent-board-web",
    }:
        return "Automatic"
    if value is True and short == "morning" and settings.get("profile") == "full":
        return "Automatic"
    return UNKNOWN


def retired_row(label, project):
    name = "Claude Remote Control" if label == "com.dotfiles.claude-remote-control" else label
    trigger = "Former launchd schedule"
    effect = UNKNOWN
    if label.endswith(".claude-remote-control"):
        effect = "Kept Remote Control available in the background"
    elif label.endswith((".agent-keepawake", ".cascade-caffeinate")):
        effect = "Could hold the Mac awake"
    guide = RETIRE_GUIDE if project == "Dotfiles" else AGENTBREW_RETIRE_GUIDE
    return row(name, project, project, trigger, "Retired", effect, "Retired label", guide)


def read_receipt(root, now):
    path = root / "dotfiles/maintenance/receipt.json"
    try:
        data = json.loads(read_regular(path, 4096))
    except (ValueError, RecursionError):
        return {}
    if not isinstance(data, dict):
        return {}
    attempted, successful, next_eligible = (data.get(key) for key in ("attempted", "successful", "next_eligible"))
    status = data.get("status")
    if not all(type(value) is int for value in (attempted, successful, next_eligible)):
        return {}
    if not 0 < attempted <= now or not 0 <= successful <= now or next_eligible != attempted + WEEK:
        return {}
    if status == "succeeded":
        if successful < attempted:
            return {}
    elif status not in ("running", "failed") or successful > attempted:
        return {}
    return {
        "last_run": attempted, "last_success": successful or None, "next_eligible": next_eligible,
        "last_result": {"running": "Started", "succeeded": "Succeeded", "failed": "Failed"}[status],
        "freshness": "Stale" if now >= next_eligible else "Fresh",
    }


def weekly_row(root, now):
    entry = row(
        "Weekly work-session maintenance", "Dotfiles", "Dotfiles",
        "First eligible work session each week", "Work-session only",
        "Can prune scratch, update packages and maintain eligible Git repos",
        "Owner Mac and weekly eligibility; dotfiles.weeklyProtect per Git repo",
        "Set dotfiles.weeklyProtect to true to protect a Git repo. See Work-session maintenance in the Dotfiles documentation.",
        "Maintain the development setup during work sessions",
    )
    entry.update(read_receipt(root, now))
    return entry


def attention(entry):
    if entry["disabled"] is True and entry["running"] is True:
        return "Disabled but running", 0
    if entry["approved_mode"] == "Retired":
        evidence = (entry["installed"], entry["loaded"])
        if True in evidence:
            return "Retired but present", 1
        if evidence == (False, False):
            return "Retired and absent", 5
        return "Retired state unknown", 4
    if entry["approved_mode"] == "Off" and entry["loaded"] is True:
        return "Off but loaded", 1
    if entry["last_result"] == "Failed":
        return "Last run failed", 2
    if entry["last_result"].startswith("Exit status ") and entry["last_result"] != "Exit status 0":
        return "Nonzero exit status", 2
    if entry["freshness"] == "Stale":
        return "Stale receipt", 3
    if entry["running"] is True:
        return "Running", 5
    if entry["loaded"] is True:
        return "Loaded and idle", 5
    if entry["disabled"] is True:
        return "Disabled", 5
    if entry["loaded"] is False:
        return "Unloaded", 5
    return "Unknown", 5


def background_services():
    now = int(time.time())
    result = {"observed_at": now, "status": "unknown", "services": []}
    home = Path.home()
    environment = dashboard_environment(home)
    settings = policy(environment)
    if settings.get("is_enterprise") is True:
        result["status"] = "off"
        return result
    if settings.get("is_enterprise") is not False or settings.get("profile") not in ("core", "full"):
        return result

    launchctl = os.environ.get("DOTFILES_LAUNCHCTL", "/bin/launchctl")
    with ThreadPoolExecutor(max_workers=2) as pool:
        jobs = pool.submit(output, launchctl, "list")
        overrides = pool.submit(output, launchctl, "print-disabled", f"gui/{os.getuid()}")
        loaded, disabled = loaded_jobs(jobs.result()), disabled_jobs(overrides.result())
    entries = []
    for short, (name, trigger, effects, setting, purpose) in DOTFILES.items():
        approved = dotfiles_mode(short, setting, settings)
        reversal = "Review launchagents_off or the job setting in Dotfiles."
        if short == "telemetry":
            reversal = "Review consent with dotfiles telemetry. Use dotfiles telemetry off to withdraw consent."
        entries.append(("com.dotfiles." + short, row(name, "Dotfiles", "Dotfiles", trigger, approved, effects, setting, reversal, purpose)))
    for short, (name, trigger, effects, setting, reversal, purpose) in AGENTBREW.items():
        entries.append(("com.agentbrew." + short, row(name, "AgentBrew", "AgentBrew", trigger, UNKNOWN, effects, setting, reversal, purpose)))
    for interval in ("hourly", "daily", "weekly"):
        approved = "Off" if settings.get("git_maintenance") is False else "Automatic"
        entries.append((f"org.git-scm.git.{interval}", row(
            f"Git maintenance ({interval})", "Git", "Git via Dotfiles", interval.title(), approved,
            "Maintains registered Git repositories", "git_maintenance",
            "Turn off git_maintenance in the Dotfiles settings.", "Keep repository operations responsive",
        )))
    for label in retired_labels():
        entries.append((label, retired_row(label, "Dotfiles")))
    for short in ("quota-sprint", "watch", "drift"):
        label = "com.agentbrew." + short
        entries.append((label, retired_row(label, "AgentBrew")))

    rows = []
    for label, entry in entries:
        observe(entry, label, home, loaded, disabled)
        rows.append(entry)
    if settings.get("owner_machine") is True:
        binding = environment.get("XDG_STATE_HOME")
        root = Path(binding) if isinstance(binding, str) else Path("")
        rows.append(weekly_row(root if root.is_absolute() else home / ".local/state", now))
    for entry in rows:
        entry["attention"], rank = attention(entry)
        entry["needs_attention"] = rank < 5
        entry["_rank"] = rank
    rows.sort(key=lambda entry: (entry.pop("_rank"), entry["project"], entry["name"].casefold()))
    return {"observed_at": now, "status": "available", "services": rows}
