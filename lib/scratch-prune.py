"""Bound one scratch job and batch the temp directory pass."""

import bisect
import fcntl
import os
import re
import secrets
import shutil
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
    # Stop starting removals at the deadline. Let an active rm or Git finish.
    deadline = time.monotonic() + limit
    os.environ["SCRATCH_DEADLINE"] = str(deadline)
    os.environ["SCRATCH_LIMIT"] = str(limit)
    result = subprocess.run(command, start_new_session=True, pass_fds=(lock,))
    if result.returncode == 124 or time.monotonic() >= deadline:
        root = os.environ.get("AGENT_SCRATCH_TMP_DIR")
        if not root and sys.platform == "darwin":
            root = subprocess.getoutput("getconf DARWIN_USER_TEMP_DIR")
        try:
            left = len(os.listdir(root)) if root else 0
        except OSError:
            left = "unknown"
        print(f"agent-scratch-prune: time limit reached, {left} temp entries left")
    return 0 if result.returncode == 124 else result.returncode


def remaining():
    seconds = float(os.environ.get("SCRATCH_DEADLINE", "inf")) - time.monotonic()
    if seconds <= 0:
        raise SystemExit(124)
    return seconds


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


def read_processes(*args):
    result = subprocess.run(args, capture_output=True, timeout=min(30, remaining()))
    if result.returncode or result.stderr or not result.stdout.strip():
        raise ValueError("incomplete process snapshot")
    return os.fsdecode(result.stdout)


def listing():
    data = read_processes("lsof", "-nP", "-u", str(os.getuid()), "-Fn")
    if any(line.startswith(("lsof:", "WARNING:")) for line in data.splitlines()):
        raise ValueError("incomplete process snapshot")
    return data


def refresh(roots):
    paths = [line[1:] for line in listing().split("\n") if line.startswith("n/")]
    return Active(paths, read_processes("ps", "-axww", "-o", "command="), roots)


def scan(path, cutoff):
    """Ignore directory timestamps. Never follow links or accept partial scans."""
    pending = [path]
    blocks = 0
    found = git = False
    while pending:
        remaining()
        item = pending.pop()
        info = os.lstat(item)
        if info.st_uid != os.getuid():
            return None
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


def remove(root, path, expected, log):
    """Pin both parents. Never recurse through the original name after rename."""
    remaining()
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    name = os.path.basename(path)
    trash = ".agent-scratch-trash-" + secrets.token_hex(16)
    parent = os.open(root, flags)
    try:
        os.mkdir(trash, 0o700, dir_fd=parent)
        private = os.open(trash, flags, dir_fd=parent)
        try:
            folder = os.fstat(private)
            if folder.st_uid != os.getuid() or folder.st_mode & 0o077:
                return False
            remaining()
            last = os.stat(name, dir_fd=parent, follow_symlinks=False)
            if not os.path.samestat(last, expected) or last.st_ctime_ns != expected.st_ctime_ns:
                return False
            os.rename(name, "entry", src_dir_fd=parent, dst_dir_fd=private)
            # Rename changes ctime. Check the moved inode in case the source
            # was swapped between the final stat and rename. Never overwrite
            # a new arrival at the original name, even on a failed check.
            moved = os.stat("entry", dir_fd=private, follow_symlinks=False)
            if not os.path.samestat(moved, expected):
                print("agent-scratch-prune: changed entry retained in private trash", file=log)
                return False
            if stat.S_ISDIR(moved.st_mode):
                # Python 3.9 lacks rmtree(dir_fd=...). This worker is single-threaded.
                cwd = os.open(".", flags)
                try:
                    os.fchdir(private)
                    shutil.rmtree("entry")
                finally:
                    os.fchdir(cwd)
                    os.close(cwd)
            else:
                os.unlink("entry", dir_fd=private)
            return True
        finally:
            os.close(private)
            # A nonempty wrapper is evidence of an interrupted removal.
            try:
                os.rmdir(trash, dir_fd=parent)
            except OSError:
                pass
    finally:
        os.close(parent)


def temp(script, directory, days, dry):
    log = os.fdopen(3, "w", buffering=1)
    root = os.path.realpath(directory)
    if root == "/" or not os.path.isabs(directory) or not days.isdecimal():
        return 1
    roots = {directory, root, (root + "/").replace(".noindex/", "/", 1).rstrip("/")}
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
        remaining()
        batch = names[start:start + BATCH]
        if dry == "false":
            os.pwrite(lock, f"{(offset + start + len(batch)) % len(names):020d}".encode(), 0)
        candidates = []
        for name in batch:
            if name.startswith(("com.", ".com.", "..", ".agent-scratch-trash-")) or name in (".git", "TemporaryItems"):
                continue
            path = os.path.join(root, name)
            if first.holds(path) or "\n" in path:
                continue
            try:
                info = os.lstat(path)
                if info.st_uid != os.getuid() or stat.S_ISLNK(info.st_mode):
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
            remaining()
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
                    if not remove(root, path, info, log):
                        continue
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
    if sys.argv[1] == "listing":
        try:
            sys.stdout.write(listing())
        except (OSError, subprocess.SubprocessError, ValueError):
            sys.exit(1)
        sys.exit(0)
    action = {"run": run, "temp": temp}[sys.argv[1]]
    sys.exit(action(*sys.argv[2:]))
