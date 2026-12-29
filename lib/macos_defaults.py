"""Typed defaults for setup and once-per-major upgrades on this Mac."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import re
import subprocess
import sys
from urllib.parse import unquote
from xml.sax.saxutils import escape

HOME = Path.home()
DATA = Path(__file__).resolve().parents[1] / "data/macos-defaults.json"
STATE = HOME / ".local/state/dotfiles/macos-defaults"
DOCK = ("com.apple.dock", "persistent-others", False)
# macOS refuses writes here to a program without Full Disk Access.
PROTECTED = "com.apple.universalaccess"
FLAGS = {"boolean": "bool", "integer": "int", "float": "float", "string": "string"}


def skips(setup):
    path = Path(os.getenv("DOTFILES_MACOS_DEFAULTS_SKIP") or HOME / ".config/dotfiles/macos-defaults-skip")
    try:
        return {tuple(line.partition("#")[0].strip().split(None, 1))
                for line in path.read_text().splitlines()}
    except FileNotFoundError:
        return set()
    except OSError:
        if setup:  # Legacy setup tolerates unreadable skip files.
            return set()
        raise


def entries(tier, skip, groups_off=()):
    if not DATA.is_file():
        raise ValueError(f"{DATA} not found")
    rows = json.loads(DATA.read_text())
    for i, row in enumerate(rows):
        if (not isinstance(row, dict)
                or not all(isinstance(row.get(k), str) and row[k]
                           for k in ("domain", "key", "section", "script"))
                or row.get("type") not in FLAGS.values() or "value" not in row
                or not all(isinstance(row.get(k, False), bool)
                           for k in ("currenthost", "expand_vars"))):
            raise ValueError(f"invalid macOS defaults data at row {i}: "
                             "type must be bool, int, float, or string")
        pair = row["domain"], row["key"]
        if (pair in skip or (tier and row["script"] != tier)
                or "defaults-" + row["script"] in groups_off):
            continue
        value = row["value"]
        if not isinstance(value, str):
            value = json.dumps(value)
        if row.get("expand_vars"):
            value = value.replace("$HOME", str(HOME))
        yield (*pair, row.get("currenthost", False)), row["type"], value


def defaults(key, operation, *args):
    domain, name, current = key
    cmd = ["defaults"] + (["-currentHost"] if current else [])
    result = subprocess.run([*cmd, operation, domain, name, *args],
                            capture_output=True, text=True)
    if result.returncode:
        if operation in ("read", "delete") and "does not exist" in result.stderr:
            return None
        reason = " ".join(result.stderr.split())
        raise ValueError(f"cannot {operation} {domain} {name}" + (f" ({reason})" if reason else ""))
    return result.stdout.removesuffix("\n")


def read_type(key):
    return defaults(key, "read-type").removeprefix("Type is ")


def defaults_record(keys):
    record = []
    for key in keys:
        value = defaults(key, "read")
        kind = "absent" if value is None else read_type(key)
        if kind not in FLAGS and kind not in ("absent", "array", "dictionary"):
            raise ValueError(f"cannot snapshot {key[0]} {key[1]} ({kind})")
        record.append((key, kind, value))
    return record


def defaults_restore(record, skip):
    failures = []
    for key, kind, value in record:
        if tuple(key[:2]) in skip:
            continue
        try:
            if kind == "absent":
                defaults(key, "delete")
                if defaults(key, "read") is not None:
                    raise ValueError("key still exists")
                continue
            if kind in ("array", "dictionary"):
                defaults(key, "write", value)
            elif kind in FLAGS:
                defaults(key, "write", "-" + FLAGS[kind], value)
            else:
                raise ValueError("unknown type")
            if read_type(key) != kind:
                raise ValueError("restored type differs")
        except ValueError as error:
            failures.append(f"{key[0]} {key[1]} ({error})")
    if failures:
        raise ValueError("undo failed for " + ", ".join(failures))


def add_missing_folders(existing):
    urls = re.findall(r'_CFURLString"?\s*=\s*"([^"]+)"', existing or "")
    present = {unquote(url.removeprefix("file://")).rstrip("/") for url in urls}
    repos = Path(os.getenv("DOTFILES_REPOS_DIR") or HOME / "apps")
    for folder, display, show in [(Path("/Applications"), 2, 1), (repos, 3, 1),
                                  (HOME / "Downloads", 1, 2)]:
        if str(folder) in present:
            continue
        tile = ('<dict><key>tile-type</key><string>directory-tile</string>'
                '<key>tile-data</key><dict>'
                f'<key>displayas</key><integer>{display}</integer>'
                f'<key>showas</key><integer>{show}</integer>'
                '<key>file-data</key><dict>'
                f'<key>_CFURLString</key><string>{escape(folder.as_uri())}</string>'
                '<key>_CFURLStringType</key><integer>15</integer></dict></dict></dict>')
        defaults(DOCK, "write", "-array-add", tile)


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data))
    tmp.replace(path)


def upgrade(args, skip):
    marker = STATE / "major"
    undo = STATE / "undo.json"
    if args.undo:
        defaults_restore(json.loads(undo.read_text())["record"], skip)
        return
    version = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    if not re.fullmatch(r"[1-9][0-9]*(\.[0-9]+)*", version):
        raise ValueError("invalid macOS version")
    major = int(version.split(".")[0])
    groups_off = os.getenv("DOTFILES_MACOS_GROUPS_OFF", "").split(",")
    dock = args.profile != "core" and "defaults-visual" not in groups_off and DOCK[:2] not in skip
    if not marker.exists():
        # Initial chezmoi setup already applied the selected tiers.
        if args.profile == "full" and dock:
            add_missing_folders(defaults(DOCK, "read"))
        save(marker, major)
        return
    if major <= int(marker.read_text()):
        return

    rows = list(entries("core" if args.profile == "core" else None, skip, groups_off))
    keys = [key for key, _, _ in rows]
    record = defaults_record(keys + ([DOCK] if dock else []))
    # A partial attempt must never replace the original pre-upgrade snapshot.
    previous = json.loads(undo.read_text()) if undo.exists() else {}
    if previous.get("major") == major:
        originals = {tuple(item[0]): item for item in previous["record"]}
        for item in record:
            originals.setdefault(item[0], item)
        snapshot = list(originals.values())
    else:
        snapshot = record
    save(undo, {"major": major, "record": snapshot})
    refused = apply_defaults(rows)
    if dock:
        add_missing_folders(record[-1][2])
    # A protected row stays refused, so only another refusal is worth a retry.
    if any(key[0] != PROTECTED for key in refused):
        raise ValueError("upgrade incomplete; it runs again at the next apply")
    save(marker, major)


def apply_defaults(rows):
    """Write every row. Warn for each refused one and return their keys."""
    refused = []
    for key, kind, value in rows:
        if key[1] == "TrackpadThreeFingerDrag" and os.getenv("DOTFILES_TRACKPAD_SWIPE_FINGERS") == "3":
            value = "false"
        try:
            defaults(key, "write", "-" + kind, value)
        except ValueError as error:
            print(f"macOS defaults: {error}; skipped this setting", file=sys.stderr)
            refused.append(key)
    return refused


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--tier", help="apply one setup tier immediately")
    mode.add_argument("--profile", choices=("core", "full"))
    mode.add_argument("--undo", action="store_true", help="restore the last upgrade snapshot")
    args = parser.parse_args()
    if os.getenv("DOTFILES_SKIP_MACOS_DEFAULTS") == "1":
        return
    skip = skips(args.tier)
    if args.tier:
        apply_defaults(list(entries(args.tier, skip)))
        return

    os.umask(0o077)
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        upgrade(args, skip)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"macOS defaults: {error}")
