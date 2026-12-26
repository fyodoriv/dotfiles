"""Filter a push's tip and diff streams by object id, never by file suffix."""
import re
import subprocess
import sys
from pathlib import Path

# Run with -I. Only the installed hook's own library can supply this module.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from picture_scan import metadata


cache = Path(sys.argv[1])
output = sys.stdout.buffer


def picture(oid):
    return cache / ("picture-" + oid.decode("ascii"))


def tip():
    # The hook already checked object presence. Use the exact sizes so a
    # header-like line inside a blob cannot change the next file boundary.
    with open(sys.argv[2], "rb") as ids, open(sys.argv[3], "rb") as sizes:
        stream = sys.stdin.buffer
        for line in ids:
            oid = line.strip()
            key, kind, length = sizes.readline().split()
            if key != oid or kind != b"blob" or stream.readline() != line:
                raise ValueError("invalid batch")
            data = stream.read(int(length))
            if len(data) != int(length) or stream.read(1) != b"\n":
                raise ValueError("short batch")
            text = metadata(data)
            if text is not None:
                picture(oid).write_bytes(text)
            output.write(line)
            output.write(data if text is None else text)
            output.write(b"\n")
        if stream.read(1) or sizes.read(1):
            raise ValueError("unexpected object")


def history():
    # Git emits a full index line before a hunk. Only replace that file's
    # additions. Names and commit messages travel in separate streams.
    skip = False
    # Ordinary tip blobs have already been classified in this ref.
    tip_ids = cache / "tip-ids"
    seen = set(tip_ids.read_bytes().splitlines()) if tip_ids.exists() else set()
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as git:
        for line in sys.stdin.buffer:
            if line.startswith(b"diff --git"):
                skip = False
            match = re.fullmatch(rb"index [0-9a-f]+\.\.([0-9a-f]{40}|[0-9a-f]{64})(?: (\d+))?\n", line)
            if match and match[2] != b"160000" and match[1].strip(b"0"):
                oid = match[1]
                path = picture(oid)
                if oid not in seen and not path.exists():
                    git.stdin.write(oid + b"\n")
                    git.stdin.flush()
                    key, kind, length = git.stdout.readline().split()
                    if key != oid or kind != b"blob":
                        raise ValueError("invalid object")
                    data = git.stdout.read(int(length))
                    if git.stdout.read(1) != b"\n":
                        raise ValueError("short object")
                    text = metadata(data)
                    if text is not None:
                        path.write_bytes(text)
                    seen.add(oid)
                if path.exists():
                    skip = True
                    (cache / "has-picture").touch()
                    output.write(b"@@\n+" + path.read_bytes().replace(b"\n", b"\n+") + b"\n")
            if not skip:
                output.write(line)
        git.stdin.close()
        if git.wait():
            raise ValueError("batch failed")


if len(sys.argv) == 4:
    tip()
    (cache / "tip-ids").write_bytes(Path(sys.argv[2]).read_bytes())
else:
    history()
