"""Profile the second full apply on a disposable Linux PR runner."""
import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

if os.getenv("GITHUB_EVENT_NAME") != "pull_request" or os.getenv("RUNNER_OS") != "Linux":
    raise SystemExit("Hosted Linux PR only")

# Time the child without replacing its EXIT trap. Keep the same wrapper on
# both passes so chezmoi can compare the rendered hashes normally.
wrapper = r'''
if [[ ${PROFILE_PHASE:-} == apply && ${PROFILE_CHILD:-} != "$0" ]]; then
  start=$EPOCHREALTIME
  PROFILE_CHILD="$0" /bin/bash "$0" "$@"
  rc=$?
  echo "SCRIPT_NAME $start $EPOCHREALTIME $rc" >> "$PROFILE_LOG"
  exit "$rc"
fi
'''

with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    home = root / "home"
    src = home / "apps/dotfiles"
    subprocess.run(["git", "clone", "-q", "--local", ".", src], check=True)
    scripts = sorted((src / ".chezmoiscripts").glob("run_*"))
    for script in scripts:
        first, rest = script.read_text().split("\n", 1)
        script.write_text(first + "\n" + wrapper.replace("SCRIPT_NAME", script.name) + rest)

    shims = root / "bin"
    shims.mkdir()
    # Doctor can change managed files such as netdata.conf. Accept the
    # overwrite in this disposable home without a TTY. Keep dotfiles apply
    # argument-free so it still measures the full fingerprint and record.
    chezmoi = shims / "chezmoi"
    chezmoi.write_text("""#!/bin/bash
if [[ $1 == apply && ! -e $PROFILE_LOG.started ]]; then
  # Doctor later invokes scripts and targeted applies of its own.
  # Only the first full apply and its children inherit this marker.
  touch "$PROFILE_LOG.started"
  export PROFILE_PHASE=apply
  set -- "$@" --force
fi
exec "$PROFILE_CHEZMOI" "$@"
""")
    chezmoi.chmod(0o755)
    shutil.copy2(src / "tests/fixtures/linux-plutil.py", shims / "plutil")
    (shims / "plutil").chmod(0o755)
    for name in ("brew defaults launchctl killall sudo pmset mas osascript softwareupdate "
                 "mdutil tccutil open codesign xattr chflags scutil systemsetup networksetup "
                 "spctl osacompile lsregister xcode-select agentbrew npm").split():
        shim = shims / name
        shim.write_text(f"""#!/bin/bash
case "{name} $1" in
  "brew --prefix") echo "{root}/fakebrew" ;;
  "launchctl print"|"defaults read") exit 1 ;;
  "defaults export") echo '<plist version="1.0"><dict/></plist>' ;;
esac
exit 0
""")
        shim.chmod(0o755)

    log = root / "times"
    env = dict(HOME=str(home), USER="fixture", SHELL="/bin/bash", CI="true",
               PATH=f"{shims}:/usr/bin:/bin", TMPDIR=tmp, PROFILE_LOG=str(log),
               PROFILE_CHEZMOI=str(Path(os.environ["RUNNER_TEMP"]) / "chezmoi"),
               DOTFILES_INSTALL_PROFILE="full", GIT_TERMINAL_PROMPT="0")

    def run(*args):
        result = subprocess.run(args, cwd=src, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode:
            print(log.read_text())
            print(result.stdout.replace(tmp, "<scratch>")[-1500:])
            result.check_returncode()
        return result.stdout

    log.touch()
    run("chezmoi", "init", "--source", str(src), "--no-tty", "--promptDefaults")
    for attempt in (1, 2):
        log.write_text("")
        (root / "times.started").unlink(missing_ok=True)
        output = run("bash", "bin/dotfiles", "apply")
        timing = re.search(r"Apply timing: chezmoi apply (\d+)s, doctor \d+s", output)
        assert timing, "Missing apply timing"
        print(attempt, timing.group())

    seconds = {}
    for row in log.read_text().splitlines():
        name, start, end, status = row.split()
        seconds[name] = seconds.get(name, 0) + float(end) - float(start)
    assert "run_before_00-refuse-foreign-source.sh" in seconds
    assert "run_after_agentbrew-sync.sh" in seconds
    for script in scripts:
        name = script.name
        mode = "once" if name.startswith("run_once_") else (
            "on change" if name.startswith("run_onchange_") else "each time")
        elapsed = f"{seconds[name]:.4f}" if name in seconds else "skipped"
        print(f"| {name} | {mode} | {elapsed} |")
    assert int(timing[1]) < 60, "Second chezmoi apply took at least 60 seconds"
    assert max(seconds.values()) <= 5, "A script exceeded five seconds"
