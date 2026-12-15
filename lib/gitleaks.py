"""Adapt Gitleaks reports to the doctor, validator and error-log sink."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


CONFIG = Path(__file__).resolve().parents[1] / ".gitleaks.toml"
BEARER = re.compile(rb"Bearer (?!REDACTED)[A-Za-z0-9._~+/=-]{20,}")


def findings(directory=None, data=None, bearer_only=False):
    command = ["gitleaks", "dir" if directory else "stdin", "--config", str(CONFIG),
               "--no-banner", "--redact", "--ignore-gitleaks-allow", "--exit-code", "42",
               "--report-format", "json", "--report-path", "-"]
    if bearer_only:
        command.extend(["--enable-rule", "dotfiles-bearer"])
    if data is not None:
        # A repository fixture comment cannot exempt backup or log content.
        data = data.replace(b"# dotfiles-secret-allowlist:", b"# fixture:")
    result = subprocess.run(command, cwd=directory, input=data, capture_output=True)
    if result.returncode not in (0, 42):
        raise ValueError("scan failed")
    report = json.loads(result.stdout)
    if not isinstance(report, list) or bool(report) != (result.returncode == 42):
        raise ValueError("invalid report")
    return report


def tracked(repo):
    # Scan the current contents, including unstaged edits, in one invocation.
    # A private, temporary tree of links keeps untracked files out of the scan.
    names = subprocess.check_output(["git", "ls-files", "-z"], cwd=repo)
    with tempfile.TemporaryDirectory() as tree:
        for name in names.split(b"\0"):
            if not name:
                continue
            relative = os.fsdecode(name)
            source = repo / relative
            if source.is_symlink() or not source.is_file():
                continue
            with source.open("rb") as stream:
                if b"\0" in stream.read(8192):
                    continue
            target = Path(tree) / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            try:
                os.link(source, target)
            except OSError:
                shutil.copyfile(source, target)
        for path in sorted({item["File"] for item in findings(directory=tree)}):
            print(path)


def backups(repair):
    home = Path.home()
    for pattern in (".claude.json.*", ".config/agentbrew/backups/*/claude.json*"):
        for path in home.glob(pattern):
            if path.is_symlink() or not path.is_file():
                continue
            data = path.read_bytes()
            if not findings(data=data, bearer_only=True):
                continue
            if repair:
                # Replace only this backup, even if it shares the live file's inode.
                with tempfile.TemporaryDirectory(dir=path.parent) as staging:
                    replacement = Path(staging) / "redacted"
                    replacement.write_bytes(BEARER.sub(b"Bearer REDACTED", data))
                    replacement.chmod(0o600)
                    replacement.replace(path)
            else:
                print(path)


def redact():
    # Mask bearer values even when they contain a built-in Gitleaks stopword.
    data = BEARER.sub(b"Bearer REDACTED", sys.stdin.buffer.read())
    lines = data.split(b"\n")
    for item in findings(data=data):
        start, end = item["StartLine"], item["EndLine"]
        if not 1 <= start <= end <= len(lines):
            raise ValueError("invalid line range")
        for index in range(start - 1, end):
            lines[index] = b"REDACTED"
    sys.stdout.buffer.write(b"\n".join(lines))


if __name__ == "__main__":
    try:
        if sys.argv[1] == "tracked":
            tracked(Path(sys.argv[2]))
        elif sys.argv[1] in ("backups", "repair"):
            backups(sys.argv[1] == "repair")
        elif sys.argv[1] == "redact":
            redact()
        else:
            sys.exit(2)
    except (OSError, subprocess.SubprocessError, ValueError, KeyError, TypeError):
        sys.exit("Gitleaks scan failed. Check the installation and .gitleaks.toml.")
