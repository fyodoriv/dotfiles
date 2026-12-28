"""Filter a push's tip and diff streams by object id, never by suffix."""
import codecs
import re
import shutil
import subprocess
import sys
from pathlib import Path

# Run with -I. Only the installed hook's own library can supply this module.
sys.path.insert(0, str(Path(__file__).resolve().parent))
from picture_scan import LIMIT, metadata


cache = Path(sys.argv[1])
output = sys.stdout.buffer
current_oid = None


def saved(oid):
    return cache / ("scan-" + oid.decode("ascii"))


def read(stream, size):
    data = stream.read(size)
    if len(data) != size:
        raise ValueError("short object")
    return data


def classify(stream, size, oid, tip=False):
    # Large objects stay on the original path. Decode BOM text in bounded
    # pieces even when it exceeds the picture limit.
    head = read(stream, min(size, 12))
    remaining = size - len(head)
    if head.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)):
        decoder = codecs.getincrementaldecoder("utf-16")()
        with saved(oid).open("wb") as dest:
            chunk = head
            while True:
                if tip:
                    output.write(chunk)
                if decoder is not None:
                    try:
                        dest.write(decoder.decode(chunk, final=not remaining).encode())
                    except UnicodeDecodeError:
                        # An arbitrary binary can start with a BOM. Finish
                        # consuming the object and keep the original bytes.
                        decoder = None
                if not remaining:
                    break
                chunk = read(stream, min(remaining, 65536))
                remaining -= len(chunk)
        if decoder is None:
            saved(oid).unlink()
        elif tip:
            output.write(b"\n")
    elif size <= LIMIT and head.startswith((b"\x89PNG", b"\xff\xd8\xff", b"GIF8", b"RIFF")):
        data = head + read(stream, remaining)
        text = metadata(data)
        if text is not None:
            saved(oid).write_bytes(text)
            saved(oid).with_suffix(".picture").touch()
        elif tip:
            output.write(data)
    else:
        if tip:
            output.write(head)
        while remaining:
            chunk = read(stream, min(remaining, 65536))
            remaining -= len(chunk)
            if tip:
                output.write(chunk)
    if read(stream, 1) != b"\n":
        raise ValueError("invalid separator")
    if tip and saved(oid).exists():
        with saved(oid).open("rb") as src:
            shutil.copyfileobj(src, output)


def tip():
    global current_oid
    with open(sys.argv[2], "rb") as ids, open(sys.argv[3], "rb") as sizes:
        stream = sys.stdin.buffer
        for line in ids:
            current_oid = oid = line.strip()
            key, kind, length = sizes.readline().split()
            if key != oid or kind != b"blob" or stream.readline() != line:
                raise ValueError("invalid batch")
            output.write(line)
            classify(stream, int(length), oid, True)
            output.write(b"\n")
            current_oid = None
        if stream.read(1) or sizes.read(1):
            raise ValueError("unexpected object")
    shutil.copyfile(sys.argv[2], cache / "tip-ids")


def emit(path):
    output.write(b"@@\n+")
    with path.open("rb") as src:
        while chunk := src.read(65536):
            output.write(chunk.replace(b"\n", b"\n+"))
    output.write(b"\n")


def history():
    global current_oid
    # A full index line precedes each Git hunk. Names and commit messages
    # travel separately. Only pictures replace additions. UTF-16 augments them.
    skip = False
    mode = None
    tip_ids = cache / "tip-ids"
    seen = set(tip_ids.read_bytes().splitlines()) if tip_ids.exists() else set()
    with subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as git:
        # Keep even a large single-line binary diff bounded. Only the
        # beginning of a line can be a Git header.
        start = True
        while line := sys.stdin.buffer.readline(65536):
            header = start
            start = line.endswith(b"\n")
            if not header or not line.startswith((b"diff --git", b"index ", b"new ")):
                if not skip:
                    output.write(line)
                continue
            if line.startswith(b"diff --git"):
                skip = False
                mode = None
                current_oid = None
            # An addition puts the mode on its own line. An update
            # normally puts it after the two object IDs.
            new_mode = re.fullmatch(rb"new (?:file )?mode ([0-7]{6})\n", line)
            if new_mode:
                mode = new_mode[1]
            match = re.fullmatch(rb"index [0-9a-f]+\.\.([0-9a-f]{40}|[0-9a-f]{64})(?: (\d+))?\n", line)
            if match and (match[2] or mode) != b"160000" and match[1].strip(b"0"):
                current_oid = oid = match[1]
                path = saved(oid)
                if oid not in seen and not path.exists():
                    git.stdin.write(oid + b"\n")
                    git.stdin.flush()
                    key, kind, length = git.stdout.readline().split()
                    if key != oid or kind != b"blob":
                        raise ValueError("invalid object")
                    classify(git.stdout, int(length), oid)
                    seen.add(oid)
                if path.exists():
                    skip = path.with_suffix(".picture").exists()
                    if skip:
                        (cache / "has-picture").touch()
                    emit(path)
            if not skip:
                output.write(line)
        git.stdin.close()
        if git.wait():
            raise ValueError("batch failed")


try:
    if len(sys.argv) == 4:
        tip()
    else:
        history()
    output.flush()
    (cache / "complete").touch()
except Exception as error:
    # Exception messages and tracebacks can contain bytes from the push.
    if current_oid and re.fullmatch(rb"[0-9a-f]{40}|[0-9a-f]{64}", current_oid):
        cause = b"text" if isinstance(error, RuntimeError) else b"object"
        (cache / "failure").write_bytes(cause + b" " + current_oid + b"\n")
    sys.exit(1)
