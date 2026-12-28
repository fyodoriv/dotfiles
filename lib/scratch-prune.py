"""Bound one scratch job and batch the temp directory pass."""

import bisect
import fcntl
import os
import re
import secrets
import select
import shutil
import signal
import socket
import stat
import subprocess
import sys
import time
from itertools import islice
from pathlib import Path

BATCH = 512


def now():
    # On macOS before Python 3.10, monotonic() has a process-local origin.
    return time.clock_gettime(time.CLOCK_MONOTONIC)


def launch(script, *args):
    """The caller owns the write end. Even SIGKILL closes it on exit."""
    command = [sys.executable, __file__, "worker", script, *args]
    with subprocess.Popen(command, stdin=subprocess.PIPE, start_new_session=True) as worker:
        # Let the weekly caller wait for read cleanup during its TERM grace
        # period. A longer removal stays protected after the caller exits.
        def cancel(*_):
            worker.stdin.close()

        signal.signal(signal.SIGTERM, cancel)
        signal.signal(signal.SIGINT, cancel)
        return worker.wait()


def supervise(command, deadline):
    """The lock owner watches the caller and every read in the job group."""
    parent, child = socket.socketpair()
    with parent, child:
        # Keep clear of the shell's log descriptors 3 and 4.
        fd = fcntl.fcntl(child, fcntl.F_DUPFD, 11)
        os.environ["SCRATCH_CONTROL"] = str(fd)
        try:
            job = subprocess.Popen(command, start_new_session=True,
                                   stdin=subprocess.DEVNULL, pass_fds=(fd,))
        finally:
            os.close(fd)
            child.close()
        with job:
            sender = None
            while True:
                wait = 0.25 if sender else max(0, deadline - now())
                # EOF on stdin and deadline expiry have the same effect.
                # Finish an acknowledged removal before acting on either.
                ready = select.select([parent] if sender else [parent, 0], [], [], wait)[0]
                if sender and not ready:
                    # A child can keep the socket open after the sender dies
                    # without sending E. Reap the shell if it was the sender.
                    if sender == job.pid and job.poll() is not None:
                        return job.returncode
                    try:
                        os.kill(sender, 0)
                    except ProcessLookupError:
                        sender = None
                        if job.poll() is not None:
                            return job.returncode
                    continue
                if not ready or 0 in ready:
                    break
                message = parent.recv(1)
                if not message:
                    if sender:
                        return job.wait()
                    try:
                        return job.wait(timeout=max(0, deadline - now()))
                    except subprocess.TimeoutExpired:
                        break
                # The shell and temp worker remove sequentially. No worker
                # can pass its start request (B) until the parent replies.
                if message == b"B":
                    # Both senders append a fixed-width decimal PID to B.
                    if not select.select([parent], [], [], 1)[0]:
                        break
                    pid = parent.recv(10)
                    if len(pid) != 10 or not pid.isdigit() or not int(pid) or now() >= deadline:
                        break
                    parent.sendall(b"Y")
                    sender = int(pid)
                elif message == b"E":
                    sender = None
            # Stop the entire read, including descendants holding pipes.
            try:
                os.killpg(job.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            job.wait()
            return 124


def worker(script, *args):
    limit = int(os.environ.get("AGENT_SCRATCH_TIMEOUT_SECONDS", "1200"))
    if limit < 1:
        return 2
    # Keep the inode stable. The kernel drops the lock even after SIGKILL.
    lock = os.open(Path.home() / ".dotfiles-scratch-prune.flock",
                   os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    info = os.fstat(lock)
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid():
        return 1
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("agent-scratch-prune: already running")
        return 0
    # No child inherits the locked open file description. The temp pass
    # reopens the same inode independently to update its numeric cursor.
    os.environ["SCRATCH_CURSOR"] = f"{info.st_dev}:{info.st_ino}"
    command = ["/bin/bash", "-c", 'source "$1" || exit 1; shift; agent_scratch_prune_main "$@"',
               "scratch-worker", script, *args]
    # Stop starting removals at the deadline. Let an active rm or Git finish.
    deadline = now() + limit
    os.environ["SCRATCH_DEADLINE"] = str(deadline)
    os.environ["SCRATCH_LIMIT"] = str(limit)
    try:
        status = supervise(command, deadline)
    finally:
        os.close(lock)
    if status == 124 or now() >= deadline:
        root = os.environ.get("AGENT_SCRATCH_TMP_DIR")
        if not root and sys.platform == "darwin":
            root = subprocess.getoutput("getconf DARWIN_USER_TEMP_DIR")
        try:
            left = len(os.listdir(root)) if root else 0
        except OSError:
            left = "unknown"
        print(f"agent-scratch-prune: time limit reached, {left} temp entries left")
    return 0 if status == 124 else status


def remaining():
    seconds = float(os.environ.get("SCRATCH_DEADLINE", "inf")) - now()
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
        name = os.path.basename(path)
        i = bisect.bisect_left(self.paths, path)
        j = bisect.bisect_left(self.paths, path + "/")
        return (name in self.commands
                or (name.endswith(".noindex") and name[:-len(".noindex")] in self.commands)
                or (i < len(self.paths) and self.paths[i] == path)
                or (j < len(self.paths) and self.paths[j].startswith(path + "/")))


def read_processes(*args):
    result = subprocess.run(args, capture_output=True, timeout=min(30, remaining()))
    if result.returncode or result.stderr or not result.stdout.strip():
        raise ValueError("incomplete process snapshot")
    return os.fsdecode(result.stdout)


def fnm_roots():
    roots = {Path.home() / ".local/state/fnm_multishells"}
    for key in ("XDG_STATE_HOME", "XDG_RUNTIME_DIR"):
        base = Path(os.environ.get(key, ""))
        if base.is_absolute():
            roots.add(base / "fnm_multishells")
    parent = Path(os.environ.get("FNM_MULTISHELL_PATH", "")).parent
    if parent.is_absolute() and parent.name == "fnm_multishells":
        roots.add(parent)
    return roots


def fnm_environments(live):
    if sys.platform == "darwin":
        yield os.fsencode(read_processes("ps", "-axEww", "-o", "command="))
    elif sys.platform == "linux":
        for pid in live:
            process = Path("/proc") / str(pid)
            try:
                if process.stat().st_uid == os.getuid():
                    yield (process / "environ").read_bytes()
            except FileNotFoundError:
                # A process (including ps itself) may already have exited.
                if process.exists():
                    raise


def fnm_snapshots():
    for relative in (".claude/shell-snapshots", ".codex/shell_snapshots"):
        folder = Path.home() / relative
        try:
            info = folder.lstat()
        except FileNotFoundError:
            continue
        if not stat.S_ISDIR(info.st_mode):
            raise ValueError("unsafe snapshot folder")
        pending = [folder]
        while pending:
            with os.scandir(pending.pop()) as entries:
                for entry in entries:
                    if entry.is_dir(follow_symlinks=False):
                        pending.append(entry.path)
                    elif entry.is_file(follow_symlinks=False):
                        fd = os.open(entry.path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
                        with os.fdopen(fd, "rb") as snapshot:
                            yield snapshot.read()
                    else:
                        raise ValueError("unsafe snapshot entry")


def fnm_references(live):
    # A child started after this snapshot inherits from a program already
    # covered by it. One snapshot protects inherited paths for the whole run.
    link = re.compile(rb"fnm_multishells/([1-9][0-9]*_[0-9]+)")
    path = re.compile(rb"(?:^|\s)PATH=" if sys.platform == "darwin" else rb"(?:^|\0)PATH=")
    protected = set()
    found_path = False
    for data in fnm_environments(live):
        found_path = found_path or path.search(data) is not None
        protected.update(link.findall(data))
    if not found_path:
        raise ValueError("missing environment list")
    for data in fnm_snapshots():
        protected.update(link.findall(data))
    # Keep only link names. A path may use an alias for the state directory.
    return {name.decode("ascii") for name in protected}


def fnm_batch(fd, names, live, protected, cutoff, dry):
    candidates = []
    for name in names:
        match = re.fullmatch(r"([1-9][0-9]*)_[0-9]+", name)
        if not match or int(match[1]) in live or name in protected:
            continue
        try:
            info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) and info.st_uid == os.getuid() and info.st_mtime < cutoff:
            candidates.append((name, info))
    if dry or not candidates:
        return len(candidates)

    # One supervisor grant covers at most BATCH atomic unlinks. A later
    # run can start from the beginning without a cursor or a staging area.
    control = int(os.environ["SCRATCH_CONTROL"])
    os.write(control, b"B%010d" % os.getpid())
    if os.read(control, 1) != b"Y":
        raise SystemExit(1)
    count = 0
    try:
        for name, info in candidates:
            remaining()
            try:
                last = os.stat(name, dir_fd=fd, follow_symlinks=False)
                if (stat.S_ISLNK(last.st_mode) and os.path.samestat(last, info)
                        and last.st_ctime_ns == info.st_ctime_ns):
                    os.unlink(name, dir_fd=fd)
                    count += 1
            except FileNotFoundError:
                continue
    finally:
        os.write(control, b"E")
    return count


def fnm(dry):
    cutoff = time.time() - 72 * 3600
    live = None
    seen = set()
    count = failed = 0
    for root in fnm_roots():
        try:
            fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError:
            failed = 1
            continue
        try:
            info = os.fstat(fd)
            key = info.st_dev, info.st_ino
            if key in seen or info.st_uid != os.getuid() or info.st_mode & 0o022:
                continue
            seen.add(key)
            if live is None:
                try:
                    rows = read_processes("ps", "-ax", "-o", "pid=").splitlines()
                    live = {int(row) for row in rows}
                    protected = fnm_references(live)
                except (OSError, ValueError, subprocess.SubprocessError):
                    print("agent-scratch-prune: usage unknown, keeping fnm links")
                    return 0
            with os.scandir(fd) as entries:
                while True:
                    remaining()
                    names = [entry.name for entry in islice(entries, BATCH)]
                    if not names:
                        break
                    count += fnm_batch(fd, names, live, protected, cutoff, dry == "true")
                    if len(names) == BATCH:
                        time.sleep(0.01)
        except OSError:
            failed = 1
        finally:
            os.close(fd)
    if seen:
        verb = "[dry-run] would remove" if dry == "true" else "removed"
        print(f"agent-scratch-prune: {verb} {count} fnm links")
    if failed:
        print("agent-scratch-prune: fnm cleanup incomplete", file=sys.stderr)
    return failed


def listing():
    data = read_processes("lsof", "-nP", "-u", str(os.getuid()), "-Fn")
    if any(line.startswith(("lsof:", "WARNING:")) or
           (line.startswith("n") and "(readlink:" in line) for line in data.splitlines()):
        raise ValueError("incomplete process snapshot")
    return data


def refresh(roots):
    paths = [line[1:] for line in listing().split("\n") if line.startswith("n/")]
    return Active(paths, read_processes("ps", "-axww", "-o", "command="), roots)


def scan(path, cutoff, changed):
    """Never follow links or accept partial scans.

    Unpacking and moving keep the content time, so the change time counts too.
    A folder's content time stays ignored.
    """
    pending = [path]
    blocks = 0
    found = git = False
    while pending:
        remaining()
        item = pending.pop()
        info = os.lstat(item)
        if info.st_uid != os.getuid() or int(info.st_ctime) > changed:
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
    control = int(os.environ["SCRATCH_CONTROL"])
    active = False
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
            # All scans and checkout checks run under the read deadline.
            # Only the final identity check and staged removal need the grant.
            os.write(control, b"B%010d" % os.getpid())
            if os.read(control, 1) != b"Y":
                raise SystemExit(1)
            active = True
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
        if active:
            os.write(control, b"E")


def temp(script, directory, days, dry):
    log = os.fdopen(3, "w", buffering=1)
    root = os.path.realpath(directory)
    if root == "/" or not os.path.isabs(directory) or not days.isdecimal():
        return 1
    roots = {directory, root, (root + "/").replace(".noindex/", "/", 1).rstrip("/")}
    paths, commands = os.fsdecode(sys.stdin.buffer.read()).split("\0", 1)
    first = Active(paths.splitlines(), commands, roots)
    start_time = int(time.time())
    cutoff = start_time - int(days) * 86400
    changed = start_time - int(os.environ.get("AGENT_SCRATCH_CTIME_IDLE_DAYS") or days) * 86400
    names = sorted(os.listdir(root))
    # A batch offset survives a deadline, without recording any temp names.
    cursor = os.open(Path.home() / ".dotfiles-scratch-prune.flock", os.O_RDWR | os.O_NOFOLLOW)
    info = os.fstat(cursor)
    if f"{info.st_dev}:{info.st_ino}" != os.environ["SCRATCH_CURSOR"]:
        return 1
    offset = int(os.pread(cursor, 20, 0) or 0) % max(len(names), 1)
    names = names[offset:] + names[:offset]
    total = count = failed = 0
    for start in range(0, len(names), BATCH):
        remaining()
        batch = names[start:start + BATCH]
        if dry == "false":
            os.pwrite(cursor, f"{(offset + start + len(batch)) % len(names):020d}".encode(), 0)
        candidates = []
        for name in batch:
            if name.startswith(("com.", ".com.", "..", ".agent-scratch-trash-")) or name in (".git", "TemporaryItems", "fnm_multishells"):
                continue
            path = os.path.join(root, name)
            if first.holds(path) or "\n" in path:
                continue
            try:
                info = os.lstat(path)
                if info.st_uid != os.getuid() or stat.S_ISLNK(info.st_mode):
                    continue
                result = scan(path, cutoff, changed)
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
                        if scan(path, cutoff, changed) != (kb, git):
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
            os.ftruncate(cursor, 0)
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
    action = {"run": launch, "worker": worker, "temp": temp, "fnm": fnm}[sys.argv[1]]
    sys.exit(action(*sys.argv[2:]))
