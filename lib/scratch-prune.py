"""Bound one scratch job and batch the temp directory pass."""

import bisect
import fcntl
import os
import re
import shutil
import signal
import stat
import subprocess
import sys
import time
from pathlib import Path

BATCH = 512


def run(script, *args):
    limit = int(os.environ.get("AGENT_SCRATCH_TIMEOUT_SECONDS", "1200"))
    if limit < 1:
        return 2
    # Keep the inode stable. The kernel drops the lock even after SIGKILL.
    lock = os.open(Path.home() / ".dotfiles-scratch-prune.flock",
                   os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    info = os.fstat(lock)
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid():
        return 1
    # Descriptors 3 and 4 carry the temp pass log through the shell.
    lock = fcntl.fcntl(lock, fcntl.F_DUPFD, 10)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("agent-scratch-prune: already running")
        return 0
    os.environ["SCRATCH_LOCK_FD"] = str(lock)
    command = ["/bin/bash", "-c", 'source "$1" || exit 1; shift; agent_scratch_prune_main "$@"',
               "scratch-worker", script, *args]
    with subprocess.Popen(command, start_new_session=True, pass_fds=(lock,)) as job:
        def kill_group():
            try:
                os.killpg(job.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            job.wait()

        def stop(*_):
            kill_group()
            raise SystemExit(1)

        signal.signal(signal.SIGTERM, stop)
        signal.signal(signal.SIGINT, stop)
        try:
            return job.wait(timeout=limit)
        except subprocess.TimeoutExpired:
            kill_group()
            root = os.environ.get("AGENT_SCRATCH_TMP_DIR")
            if not root and sys.platform == "darwin":
                root = subprocess.getoutput("getconf DARWIN_USER_TEMP_DIR")
            try:
                left = len(os.listdir(root)) if root else 0
            except OSError:
                left = "unknown"
            print(f"agent-scratch-prune: time limit reached, {left} temp entries left")
            return 0


class Active:
    """Sort once. File equality and descendant prefixes need separate lookups."""

    def __init__(self, paths, commands, roots):
        self.paths = sorted(paths)
        if not self.paths or not commands.strip():
            raise ValueError("missing process snapshot")
        self.commands = set()
        for root in roots:
            for match in re.finditer(r"(?=" + re.escape(root + "/") + r"([^/\n]+))", commands):
                self.commands.add(match[1])

    def holds(self, path):
        i = bisect.bisect_left(self.paths, path)
        j = bisect.bisect_left(self.paths, path + "/")
        return (os.path.basename(path) in self.commands
                or (i < len(self.paths) and self.paths[i] == path)
                or (j < len(self.paths) and self.paths[j].startswith(path + "/")))


def refresh(roots):
    def read(*args):
        data = subprocess.check_output(args, stderr=subprocess.DEVNULL, timeout=30)
        return os.fsdecode(data)

    listing = read("lsof", "-nP", "-u", str(os.getuid()), "-Fn")
    paths = [line[1:] for line in listing.split("\n") if line.startswith("n/")]
    return Active(paths, read("ps", "-axww", "-o", "command="), roots)


def scan(path, cutoff):
    """Ignore directory timestamps. Never follow links or accept partial scans."""
    pending = [path]
    blocks = 0
    found = git = False
    while pending:
        item = pending.pop()
        info = os.lstat(item)
        if os.path.basename(item) == ".git":
            git = True
        if stat.S_ISDIR(info.st_mode):
            with os.scandir(item) as children:
                pending.extend(child.path for child in children)
        elif stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode):
            if int(info.st_mtime) > cutoff:
                return None
            blocks += info.st_blocks
            found = True
        else:
            return None
    return (blocks // 2, git) if found else None


def safe_checkout(script, path, days, log):
    # Reuse the same git policy as scratch and worktree cleanup. The outer
    # directory has already been checked against both open-path snapshots.
    check = ('source "$1" || exit 1; PROTECTED_CHECKOUTS="$4"; '
             '_scratch_safe_to_remove "$2" "$3"')
    result = subprocess.run(["/bin/bash", "-c", check, "scratch-check", script, path, days,
                             os.environ["PROTECTED_CHECKOUTS"]], stdout=log)
    return result.returncode == 0


def temp(script, directory, days, dry):
    log = os.fdopen(3, "w", buffering=1)
    root = os.path.realpath(directory)
    if root == "/" or not os.path.isabs(directory) or not days.isdecimal():
        return 1
    roots = {directory, root, root.replace(".noindex/", "/", 1)}
    paths, commands = os.fsdecode(sys.stdin.buffer.read()).split("\0", 1)
    first = Active(paths.splitlines(), commands, roots)
    cutoff = int(time.time()) - int(days) * 86400
    names = sorted(os.listdir(root))
    # A batch offset survives a deadline, without recording any temp names.
    lock = int(os.environ["SCRATCH_LOCK_FD"])
    offset = int(os.pread(lock, 20, 0) or 0) % max(len(names), 1)
    names = names[offset:] + names[:offset]
    total = count = failed = 0
    for start in range(0, len(names), BATCH):
        batch = names[start:start + BATCH]
        if dry == "false":
            os.pwrite(lock, f"{(offset + start + len(batch)) % len(names):020d}".encode(), 0)
        candidates = []
        for name in batch:
            if name.startswith(("com.", ".com.", "..")) or name in (".git", "TemporaryItems"):
                continue
            path = os.path.join(root, name)
            if first.holds(path) or "\n" in path:
                continue
            try:
                info = os.lstat(path)
                if stat.S_ISLNK(info.st_mode):
                    continue
                result = scan(path, cutoff)
                if result:
                    kb, git = result
                    if not git or safe_checkout(script, path, days, log):
                        candidates.append((path, info, kb, git))
            except OSError:
                continue
        if not candidates:
            continue
        try:
            current = refresh(roots)
        except (OSError, subprocess.SubprocessError, ValueError):
            print("agent-scratch-prune: open paths unknown, keeping remaining entries", file=log)
            break
        for path, info, kb, git in candidates:
            try:
                now = os.lstat(path)
                if (current.holds(path) or not os.path.samestat(info, now)
                        or info.st_ctime_ns != now.st_ctime_ns):
                    continue
                verb = "[dry-run] would remove"
                if dry == "false":
                    if stat.S_ISDIR(info.st_mode):
                        # A nested write during lsof need not change the top directory.
                        if scan(path, cutoff) != (kb, git):
                            continue
                        if git and not safe_checkout(script, path, days, log):
                            continue
                        shutil.rmtree(path)
                    else:
                        os.unlink(path)
                    verb = "removed"
                display = os.path.join(directory, os.path.basename(path))
                print(f"{verb} old temp entry: {display} ({kb // 1024} MiB)", file=log)
                total += kb
                count += 1
            except OSError:
                failed = 1
    else:
        if dry == "false":
            os.ftruncate(lock, 0)
    print(f"agent-scratch-prune: {len(os.listdir(root))} temp entries left", file=log)
    print(total, count)
    return failed


if __name__ == "__main__":
    action = run if sys.argv[1] == "run" else temp
    sys.exit(action(*sys.argv[2:]))
