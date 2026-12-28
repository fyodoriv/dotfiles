"""Run the personal Mac maintenance pass from an explicit work-session start."""

import fcntl
import html
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from datetime import datetime

ROOT = Path(__file__).resolve().parents[1]
HOME_DIR = Path.home()
STATE_ROOT = Path(os.environ.get("XDG_STATE_HOME", ""))
STATE = (STATE_ROOT if STATE_ROOT.is_absolute() else HOME_DIR / ".local/state") / "dotfiles" / "maintenance"
WEEK = 7 * 24 * 60 * 60
RETRY = "dotfiles maintenance retry"


class StepError(Exception):
    """A failure safe to show in the maintenance report."""


def command(argv, seconds, *, cwd=None, env=None):
    if seconds <= 0:
        raise StepError("time limit reached before the command could start")
    try:
        with subprocess.Popen(
            argv, cwd=cwd, env=env, start_new_session=True, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            text=True, encoding="utf-8", errors="replace",
        ) as child:
            try:
                output, _ = child.communicate(timeout=seconds)
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                    child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    pass
                except ProcessLookupError:
                    pass
                try:
                    os.killpg(child.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                child.wait()
                raise StepError("time limit reached") from None
            return child.returncode, output
    except OSError:
        raise StepError("command could not start") from None


def checked(argv, seconds, **kwargs):
    status, output = command(argv, seconds, **kwargs)
    if status != 0:
        raise StepError(f"command exited {status}")
    return output


def write(name, contents, directory=STATE):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=directory, delete=False) as target:
        temporary = Path(target.name)
        try:
            target.write(contents)
            target.close()
            temporary.replace(directory / name)
        finally:
            temporary.unlink(missing_ok=True)


def receipt():
    try:
        data = json.loads((STATE / "receipt.json").read_text())
    except FileNotFoundError:
        return {}
    except (ValueError, OSError):
        raise StepError("receipt could not be read") from None
    if not isinstance(data, dict) or any(
        type(data.get(key)) is not int or not 0 <= data[key] <= int(time.time())
        for key in ("attempted", "successful")
    ):
        raise StepError("receipt has invalid timestamps")
    return data


def profile():
    if checked(["uname", "-s"], 3).strip() != "Darwin":
        return None
    template = ('{{ list (dig "owner_machine" false .) (dig "is_enterprise" true .) '
                '(dig "profile" "" .) (dig "endpoint_hardening" true .) '
                '(dig "brew_skip" (list) .) (dig "local_models_prune_days" 14 .) '
                '(dig "agent_scratch_idle_days" 30 .) | toJson }}')
    try:
        owner, enterprise, tier, signing, skip, model_days, scratch_days = json.loads(
            checked(["chezmoi", "execute-template", template], 10)
        )
    except (ValueError, StepError):
        raise StepError("machine profile could not be read") from None
    if owner is not True or enterprise is not False or tier not in ("core", "full"):
        return None
    if (type(signing) is not bool or not isinstance(skip, list)
            or type(model_days) is not int or not 0 <= model_days <= 365
            or type(scratch_days) is not int or not 7 <= scratch_days <= 365):
        raise StepError("maintenance settings are invalid")
    return tier, signing, skip, model_days, scratch_days


def housekeep_git(report):
    # Disable lazy fetch and network transports. Git still reads its config and runs hooks.
    env = dict(os.environ, GIT_ALLOW_PROTOCOL="", GIT_TERMINAL_PROMPT="0", GIT_OPTIONAL_LOCKS="0")
    for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE"):
        env.pop(key, None)
    deadline = time.monotonic() + 480

    def git(*args, cwd=None, seconds=15):
        return command(["git", "--no-lazy-fetch", *args], min(seconds, deadline - time.monotonic()),
                       cwd=cwd, env=env)

    status, registrations = git("config", "--global", "--includes", "-z", "--get-all", "maintenance.repo")
    if status not in (0, 1):
        raise StepError("could not read Git maintenance registrations")
    registered_paths = dict.fromkeys(filter(None, registrations.split("\0")))
    if not registered_paths:
        report.append("Git skipped: no registered repositories.")
        return

    maintained = set()
    checkouts = set()
    failed = False
    for number, registered in enumerate(registered_paths, 1):
        if time.monotonic() >= deadline:
            raise StepError("Git time limit reached; remaining registrations were skipped")
        label = f"Git registration {number}"
        repo = Path(registered)
        if not repo.is_absolute() or not (repo / ".git").exists():
            report.append(f"{label} skipped: checkout missing.")
            continue
        repo = repo.resolve()
        if repo in checkouts:
            continue
        checkouts.add(repo)
        try:
            status, branch = git("symbolic-ref", "-q", "HEAD", cwd=repo)
            if status != 0:
                report.append(f"{label} skipped: detached or unreadable HEAD.")
                continue
            status, directory = git("rev-parse", "--absolute-git-dir", cwd=repo)
            if status != 0:
                raise StepError("Git directory unavailable")
            git_dir = Path(directory.strip())
            status, protected = git("config", "--bool", "--get", "dotfiles.weeklyProtect", cwd=repo)
            if status not in (0, 1) or protected.strip() == "true" or repo == ROOT:
                report.append(f"{label} skipped: protected checkout.")
                continue
            if any((git_dir / marker).exists() for marker in (
                "locked", "index.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
                "rebase-apply", "rebase-merge", "sequencer", "BISECT_START",
            )):
                report.append(f"{label} skipped: locked or Git operation in progress.")
                continue
            status, changes = git("status", "--porcelain=v1", "--untracked-files=normal",
                                  "--ignore-submodules=none", cwd=repo)
            if status != 0 or changes:
                report.append(f"{label} skipped: dirty or unreadable checkout.")
                continue
            status, upstream = git("rev-parse", "--symbolic-full-name", "@{upstream}", cwd=repo)
            upstream = upstream.strip()
            if status != 0 or not upstream.startswith("refs/remotes/"):
                report.append(f"{label} skipped: no remote-tracking upstream.")
                continue
            status, commits = git("rev-list", "--left-right", "--count", f"HEAD...{upstream}", cwd=repo)
            if status != 0:
                raise StepError("could not compare cached upstream")
            ahead, behind = map(int, commits.split())
            if ahead:
                report.append(f"{label} skipped: ahead or divergent.")
                continue
            if behind:
                status, gitlinks = git("ls-files", "--stage", cwd=repo)
                if status != 0 or any(line.startswith("160000 ") for line in gitlinks.splitlines()):
                    report.append(f"{label} skipped: submodules require a manual fast-forward.")
                    continue
                status, old_head = git("rev-parse", "HEAD", cwd=repo)
                if status != 0:
                    raise StepError("could not record the previous HEAD")
                status, target = git("rev-parse", "--verify", upstream, cwd=repo)
                if status != 0 or git("merge-base", "--is-ancestor", old_head.strip(), target.strip(), cwd=repo)[0]:
                    raise StepError("cached upstream moved")
                status, tree_changes = git("diff-tree", "--raw", "-r", old_head.strip(), target.strip(), cwd=repo)
                if status != 0 or any(
                    line.startswith(":") and line.split()[1] == "160000" for line in tree_changes.splitlines()
                ):
                    report.append(f"{label} skipped: submodule changes need a manual fast-forward.")
                    continue
                if (git("symbolic-ref", "-q", "HEAD", cwd=repo) != (0, branch)
                        or git("rev-parse", "HEAD", cwd=repo) != (0, old_head)
                        or git("status", "--porcelain=v1", "--untracked-files=normal", cwd=repo) != (0, "")):
                    raise StepError("checkout changed during inspection")
                status, _ = git("-c", "maintenance.auto=false", "merge", "--ff-only",
                                "--no-autostash", "--no-overwrite-ignore",
                                target.strip(), cwd=repo, seconds=60)
                if status != 0:
                    raise StepError("fast-forward refused; inspect local Git policy and checkout")
                report.append(f"{label} fast-forwarded to {target.strip()[:12]}. "
                              f"Previous commit for recovery: {old_head.strip()[:12]}.")
            status, common = git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=repo)
            if status != 0:
                raise StepError("could not find the shared Git directory")
            if common not in maintained:
                status, _ = git("maintenance", "run", "--no-detach", "--task=commit-graph",
                                "--task=loose-objects", "--task=incremental-repack", "--task=pack-refs",
                                cwd=repo, seconds=90)
                if status != 0:
                    raise StepError("local Git maintenance failed")
                maintained.add(common)
                report.append(f"{label}: local Git maintenance completed.")
        except StepError as error:
            failed = True
            report.append(f"{label} failed: {error}.")
    report.append("Git used cached remote-tracking refs. Their current remote state was not checked.")
    if failed:
        raise StepError("one or more Git registrations need review")


def packages(settings, report):
    tier, signing, skip, _, _ = settings
    if signing:
        report.append("Homebrew formulas require endpoint signing on this profile. Review them in a terminal.")
    if not shutil.which("brew"):
        report.append("Homebrew skipped: unavailable.")
        return
    approved = {kind: set() for kind in ("brew", "cask")}
    for line in (ROOT / f"Brewfile.{tier}").read_text().splitlines():
        match = re.match(r'^(brew|cask) "([a-zA-Z0-9][a-zA-Z0-9_.@+-]*)"', line)
        if match and match[2] not in skip:
            approved[match[1]].add(match[2])
    env = dict(os.environ, HOMEBREW_NO_SUDO="1", HOMEBREW_NO_AUTO_UPDATE="1",
               HOMEBREW_NO_ANALYTICS="1", HOMEBREW_NO_INSTALL_CLEANUP="1",
               HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK="1", NONINTERACTIVE="1")
    outdated = json.loads(checked(["brew", "outdated", "--json=v2"], 90, env=env))
    deadline = time.monotonic() + 600
    upgraded = 0
    skipped = 0
    for kind, flag, tap in (("formulae", "--formula", "homebrew/core"), ("casks", "--cask", "homebrew/cask")):
        if signing and kind == "formulae":
            continue
        for entry in outdated[kind]:
            if isinstance(entry, str) and kind == "casks":
                entry = {"name": entry}
            if not isinstance(entry, dict):
                skipped += 1
                continue
            name = entry.get("name")
            if name not in approved["brew" if kind == "formulae" else "cask"] or entry.get("pinned"):
                skipped += 1
                continue
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise StepError("Homebrew time limit reached; remaining upgrades were skipped")
            qualified = f"{tap}/{name}"
            info = json.loads(checked(["brew", "info", flag, "--json=v2", qualified],
                                      min(30, remaining), env=env))[kind][0]
            if info.get("tap") != tap or not info["installed"]:
                skipped += 1
                continue
            if kind == "casks" and (
                not info.get("sha256") or info["sha256"] == "no_check"
                or not info.get("artifacts")
                or any(set(artifact) - {"app", "zap"} for artifact in info["artifacts"])
                or set(info.get("depends_on") or {}) - {"macos", "arch"}
            ):
                report.append(f"Homebrew skipped {name}: cask needs manual review.")
                continue
            if kind == "casks":
                app_artifacts = [item for artifact in info["artifacts"] for item in artifact.get("app", [])]
                app_paths = [item.get("target") if isinstance(item, dict) else item for item in app_artifacts]
                bundles = [Path(path).name for path in app_paths if isinstance(path, str) and path.endswith(".app")]
                try:
                    processes = checked(["ps", "-axo", "comm="], min(5, deadline - time.monotonic()))
                except StepError:
                    processes = ""
                if not bundles or not processes.strip():
                    report.append(f"Homebrew skipped {name}: running app could not be checked. Upgrade manually.")
                    continue
                names = {Path(line.strip()).name for line in processes.splitlines()}
                if any(f"/{bundle}/Contents/" in processes or Path(bundle).stem in names for bundle in bundles):
                    report.append(f"Homebrew skipped {name}: app is running. Upgrade manually after it closes.")
                    continue
            # Fully qualified names keep upgrades on the existing official sources.
            try:
                checked(["brew", "upgrade", flag, qualified], min(240, deadline - time.monotonic()), env=env)
            except StepError as error:
                raise StepError(f"{name}: {error}; verify the installed version before retrying") from None
            versions = checked(["brew", "list", flag, "--versions", qualified],
                               min(30, deadline - time.monotonic()), env=env).strip()
            before = ", ".join(v for v in (entry.get("installed_versions") or [])
                               if isinstance(v, str) and re.fullmatch(r"[\w.,@+ -]+", v))
            after = versions if re.fullmatch(r"[\w.,@+ -]+", versions) else "see brew list --versions"
            report.append(f"Homebrew upgraded {name}. Installed: {after}. Previous: {before or 'unknown'}.")
            upgraded += 1
    report.append(f"Homebrew upgraded {upgraded} packages using available metadata. "
                  f"Skipped {skipped} pinned, opted-out, unmanaged or unofficial packages.")


def diagnostics(report):
    status, output = command([str(ROOT / "bin/dotfiles-doctor"), "--json"], 180,
                             env=dict(os.environ, DOTFILES_TELEMETRY="0"))
    findings = json.loads(output)
    for result in findings:
        check_id = result.get("id")
        if result.get("status") == "fail" and isinstance(check_id, str) and re.fullmatch(r"[\w.-]+", check_id):
            report.append(f"Doctor finding: {check_id}.")
    if status:
        raise StepError("run dotfiles doctor for the report-only findings")
    report.append("Dotfiles diagnostics passed.")


def memory(report):
    if not shutil.which("agentbrew"):
        report.append("Memory skipped: Agentbrew unavailable.")
        return
    info = json.loads(checked(["agentbrew", "memory", "status", "--json"], 30))
    if info.get("enabled") is not True:
        report.append("Memory skipped: disabled.")
        return
    if not info.get("dbExists"):
        raise StepError("memory database missing; run agentbrew memory status")
    sync = info.get("projectMemorySync") or {}
    stale = sync.get("stale")
    if type(stale) is int and stale >= 0:
        report.append(f"Memory review: {stale} project stores have unsynced changes. "
                      "Review stale knowledge locally before updating it.")
    else:
        report.append("Memory review: no freshness evidence; run agentbrew memory sync-projects --check.")
    report.append("Memory database is present. Content review requires the owner.")


def scratch(settings, report):
    _, _, _, model_days, scratch_days = settings
    # The cleanup stops itself at 840 s, so its report arrives before the 900 s kill.
    env = dict(os.environ, LOCAL_MODELS_PRUNE_DAYS=str(model_days),
               AGENT_SCRATCH_DIR_IDLE_DAYS=str(scratch_days), AGENT_SCRATCH_TIMEOUT_SECONDS="840")
    status, output = command([str(ROOT / "bin/agent-scratch-prune"), "--weekly"], 900, env=env)
    for line in output.splitlines():
        if re.fullmatch(r"removed unreserved model: [A-Za-z0-9_./:@+-]+ \([0-9.]+ [KMGTP]?B\)", line):
            report.append(line)
        elif line in (
            "local-models: no reservation found; refusing to prune.",
            "local-models: Ollama cannot list models; skipping prune.",
        ):
            report.append(line)
        elif re.fullmatch(r"agent-scratch-prune: freed [0-9.]+ GiB in [0-9]+ item\(s\)", line):
            report.append(line)
        elif re.fullmatch(r"local-models: time limit reached; [0-9]+ model\(s\) not looked at; "
                          r"the next run starts again from the full list", line):
            report.append(line)
        elif line == "agent-scratch-prune: scratch skipped (active working directories could not be checked)":
            report.append("Scratch skipped: active working directories could not be checked.")
    if status:
        raise StepError("scratch or model cleanup needs review; run agent-scratch-prune --dry-run")
    if "agent-scratch-prune: scratch skipped " in output:
        return
    if "agent-scratch-prune: time limit reached" in output:
        report.append("Cleanup reached its time limit before it finished. Models it did not look at "
                      "are not counted; the next run starts again.")
        return
    if "agent-scratch-prune: freed " not in output:
        report.append("Scratch skipped: cleanup is busy or a real-time app is running.")
    else:
        report.append("Scratch and model cleanup ran. Recover a model by downloading its tag again.")


def date(epoch):
    return datetime.fromtimestamp(epoch).astimezone().strftime("%a %b %d, %Y at %H:%M %Z") if epoch else "never"


def run_pass(previous, settings):
    attempted = int(time.time())
    started = time.monotonic()
    successful = previous.get("successful", 0)
    result = {"attempted": attempted, "successful": successful,
              "next_eligible": attempted + WEEK, "status": "running"}
    write("receipt.json", json.dumps(result) + "\n")
    report = []
    had_failure = False
    phases = (
        ("Local Git", lambda: housekeep_git(report)),
        ("Homebrew", lambda: packages(settings, report)),
        ("Scratch and models", lambda: scratch(settings, report)),
        ("Diagnostics", lambda: diagnostics(report)),
        ("Memory", lambda: memory(report)),
    )
    for name, run in phases:
        try:
            run()
        except Exception as error:
            had_failure = True
            reason = str(error) if isinstance(error, StepError) else "inspection failed"
            report.append(f"{name} failed: {reason}. Review this phase and run {RETRY}.")
    # Full apply can run installers and security-sensitive hooks, so only a
    # separately reviewed, bounded target can join the maintenance pass.
    report.append("Config apply skipped: use dotfiles diff to review changes and apply them separately.")
    result["status"] = "failed" if had_failure else "succeeded"
    if not had_failure:
        result["successful"] = int(time.time())
    header = [
        f"Result: {result['status']}",
        f"Attempted: {date(attempted)}",
        f"Last successful: {date(result['successful'])}",
        f"Next eligible: {date(result['next_eligible'])}",
        f"Elapsed: {round(time.monotonic() - started)} seconds",
    ]
    page = report_page(header + report)
    if had_failure:
        write("last-failure.html", page)
    write("latest.html", page)
    write("receipt.json", json.dumps(result) + "\n")
    return int(had_failure)


def report_page(lines):
    items = "".join(f"<li>{html.escape(line)}</li>\n" for line in lines)
    return ('<!doctype html><html lang="en"><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width, initial-scale=1">'
            '<title>Dotfiles maintenance</title>'
            '<style>html{color-scheme:light dark}body{max-width:52rem;margin:2rem auto;padding:0 1rem;'
            'font:1rem/1.6 system-ui}</style>'
            f"<main><h1>Dotfiles maintenance</h1><ul>{items}</ul></main></html>\n")


def startup_failure(reason, directory=STATE, *, record_attempt=False):
    page = report_page([f"Maintenance could not start: {reason}.", f"After correcting it, run {RETRY}."])
    if directory == STATE:
        write("last-failure.html", page)
    else:
        write("maintenance-startup-failure.html", page, directory)
    if record_attempt:
        attempted = int(time.time())
        write("receipt.json", json.dumps({"attempted": attempted, "successful": 0,
              "next_eligible": attempted + WEEK, "status": "failed"}) + "\n")
    print(f"Dotfiles maintenance: {reason}.", file=sys.stderr)
    return 1


def owned_directory(path, disallowed_permissions):
    return (not path.is_symlink() and path.is_dir() and path.stat().st_uid == os.getuid()
            and not path.stat().st_mode & disallowed_permissions)


def worker(mode):
    if mode == "work-session" and owned_directory(STATE, 0o077):
        try:
            if time.time() < receipt().get("attempted", 0) + WEEK:
                return 0
        except StepError:
            pass  # Record invalid state only after selecting the personal profile and taking its lock.
    if profile() is None:
        return 0
    try:
        STATE.mkdir(parents=True, exist_ok=True)
    except OSError:
        pass  # Report safely in the parent if the state path cannot be created.
    if not owned_directory(STATE, 0o077) or STATE.stat().st_mode & 0o700 != 0o700:
        reason = "maintenance state must be a private directory owned by the current user"
        if owned_directory(STATE.parent, 0o022):
            return startup_failure(reason, STATE.parent)
        raise StepError(reason)
    flags = os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW
    with os.fdopen(os.open(STATE / "pass.lock", flags, 0o600), "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Dotfiles maintenance skipped: a pass is running.")
            return 0
        settings = profile()
        if settings is None:
            return 0
        try:
            applied = checked(["chezmoi", "source-path"], 5).strip()
            if not applied or Path(applied).resolve() != ROOT or not (ROOT / ".git").exists():
                raise StepError("run maintenance from the applied dotfiles checkout")
        except (StepError, OSError):
            return startup_failure("run maintenance from the applied dotfiles checkout")
        try:
            previous = receipt()
        except StepError as error:
            if mode != "retry":
                return startup_failure(str(error), record_attempt=True)
            previous = {"status": "failed"}
        if mode == "retry":
            if previous.get("status") not in ("running", "failed"):
                print("Dotfiles maintenance: no failed or interrupted pass to retry.")
                return 0
        elif time.time() < previous.get("attempted", 0) + WEEK:
            return 0
        result = run_pass(previous, settings)
        print(f"Dotfiles maintenance report: {STATE / 'latest.html'}")
        return result


def main(args):
    if args not in (["work-session"], ["retry"], ["status"]):
        print("Usage: dotfiles maintenance <work-session|retry|status>", file=sys.stderr)
        return 2
    os.umask(0o077)
    mode = args[0]
    if mode == "status":
        print(json.dumps(receipt()))
        return 0
    if mode == "retry":
        return worker(mode)
    # The launcher does not wait for profile reads, locking or maintenance.
    # Detach entirely from the caller's terminal and process group.
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    pid = os.fork()
    if pid != 0:
        return 0
    os.setsid()
    with open(os.devnull, "r+b") as sink:
        for fd in (0, 1, 2):
            os.dup2(sink.fileno(), fd)
    return worker(mode)


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (StepError, OSError) as error:
        message = str(error) if isinstance(error, StepError) else "maintenance state is unavailable"
        print(f"Dotfiles maintenance: {message}.", file=sys.stderr)
        sys.exit(1)
