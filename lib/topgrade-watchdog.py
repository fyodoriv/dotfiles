"""Watch one unattended Topgrade invocation and its private process group."""

import os
import re
import selectors
import signal
import subprocess
import sys
import time


# Topgrade uses horizontal bars for piped output and box drawing for a TTY.
BANNER = re.compile(r"^(?:――|──) (?:\([^)]*\) )?(?:\d\d:\d\d:\d\d - )?(.+?) [―─]+\s*$")
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")


def group_children(leader):
    """Include reparented descendants that still belong to this run."""
    listing = subprocess.check_output(
        ["ps", "-axo", "pid=,pgid=,stat="], text=True, timeout=2,
    )
    children = []
    for row in listing.splitlines():
        pid, group, status = row.split()
        if int(group) == leader and int(pid) != leader and not status.startswith("Z"):
            children.append(int(pid))
    return children


def signal_child(pid, group, sig):
    try:
        if os.getpgid(pid) == group:
            os.kill(pid, sig)
    except ProcessLookupError:
        pass


def stop_children(leader, children, sig, grace):
    for pid in children:
        signal_child(pid, leader, sig)
    deadline = time.monotonic() + grace
    while children and time.monotonic() < deadline:
        time.sleep(0.1)
        children = group_children(leader)
    return children


def interrupt_step(leader):
    # Freeze the runner briefly so it cannot launch the next step while its
    # stalled children exit. Resume it so Topgrade records the failed step.
    try:
        os.kill(leader, signal.SIGSTOP)
    except ProcessLookupError:
        return False
    try:
        children = group_children(leader)
        if not children:
            return False
        children = stop_children(leader, children, signal.SIGTERM, grace=2)
        return not stop_children(leader, children, signal.SIGKILL, grace=1)
    finally:
        signal_child(leader, leader, signal.SIGCONT)


def stop_group(process):
    # Keep the group leader unreaped until after signaling the group.
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            break
        if sig == signal.SIGTERM:
            time.sleep(2)
    try:
        process.wait(timeout=2)
    except subprocess.TimeoutExpired:
        print("Topgrade did not exit after SIGKILL.", file=sys.stderr)


def watch(process, idle_seconds):
    step = "Topgrade startup"
    partial = b""
    timed_out = False
    interrupted = False
    deadline = time.monotonic() + idle_seconds
    with selectors.DefaultSelector() as selector:
        selector.register(process.stdout, selectors.EVENT_READ)
        while True:
            remaining = max(0, deadline - time.monotonic())
            if not selector.get_map():
                try:
                    rc = process.wait(timeout=remaining)
                    if timed_out:
                        return 124
                    return rc if rc >= 0 else 128 - rc
                except subprocess.TimeoutExpired:
                    pass
            elif selector.select(remaining):
                data = os.read(process.stdout.fileno(), 65536)
                if not data:
                    selector.unregister(process.stdout)
                    continue
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
                *lines, partial = (partial + data).split(b"\n")
                partial = partial[-4096:]
                for line in lines:
                    match = BANNER.fullmatch(ANSI.sub("", line.decode(errors="replace")))
                    if match:
                        step = match[1]
                        interrupted = False
                deadline = time.monotonic() + idle_seconds
                continue

            timed_out = True
            print(f"\n{step} stalled after {idle_seconds}s without output.", flush=True)
            if interrupted or not interrupt_step(process.pid):
                print("Stopping Topgrade because the stalled step cannot resume.", flush=True)
                return 124
            interrupted = True
            deadline = time.monotonic() + idle_seconds


SIGNALS = (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGALRM)


def on_signal(signum, _frame):
    raise SystemExit(128 + signum)


def main():
    try:
        idle_seconds = int(os.environ.get("DOTFILES_UPGRADE_IDLE_SECONDS", "300"))
        if not 1 <= idle_seconds <= 3600:
            raise ValueError
    except ValueError:
        print("DOTFILES_UPGRADE_IDLE_SECONDS must be 1 to 3600.", file=sys.stderr)
        return 2
    for sig in SIGNALS:
        signal.signal(sig, on_signal)
    process = None
    try:
        process = subprocess.Popen(
            sys.argv[1:], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, start_new_session=True,
        )
        return watch(process, idle_seconds)
    except (OSError, subprocess.SubprocessError) as exc:
        print(f"Topgrade watchdog: {exc}", file=sys.stderr)
        return 1
    finally:
        if process is not None:
            if process.returncode is None:
                for sig in SIGNALS:
                    signal.signal(sig, signal.SIG_IGN)
                stop_group(process)
            process.stdout.close()


if __name__ == "__main__":
    sys.exit(main())
