"""Count the rollout 4 SQL candidates without running doctor or osquery."""

import argparse
import re
import shlex
import sqlite3
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
SAMPLE = "c70206961f17ba2b66acb055b612b1a82ec36bf5"
MODULES = ("security", "macos", "resilience", "git", "workflow")
CHECK = re.compile(r'^\s*check(?:_advisory|_defaults|_managed|_symlink)? "([^"]+)"')


def inventory():
    for module in MODULES:
        source = subprocess.check_output(
            ["git", "show", f"{SAMPLE}:modules/{module}/doctor.sh"],
            cwd=HERE, text=True,
        )
        for line in source.splitlines():
            match = CHECK.match(line)
            if match:
                yield module, match[1], line.strip()


def fixture():
    db = sqlite3.connect(":memory:")
    db.executescript("""
        CREATE TABLE preferences(domain, key, host, subkey, value TEXT);
        CREATE TABLE file(path, type, mode, symlink, symlink_target_path);
        CREATE TABLE signature(path, authority);
        CREATE TABLE homebrew_packages(prefix, type, name);
        CREATE TABLE mounts(path, blocks, blocks_available);
    """)
    return db


def verify(db, sql, source, check_id):
    # Bind only synthetic values. Never consult the machine being audited.
    bindings = dict.fromkeys(re.findall(r":(\w+)", sql), "fixture")
    result = db.execute(sql, bindings).fetchall()
    # These shell checks explicitly allow the item to be absent.
    absent_ok = check_id in {
        "security.no_framework_python",
        "security.ollama_no_duplicate_supervisor",
        "macos.dock_no_static_only",
        "git.personal_disabled_but_file_exists",
        "resilience.amphetamine_power_protect",
    }
    if result != [(int(absent_ok),)]:
        raise ValueError(f"{check_id}: unexpected result for absent item: {result}")
    if not source.startswith("check_defaults "):
        return

    domain, key, expected, kind = shlex.split(source)[-4:]
    if domain == "NSGlobalDomain":
        domain = ".GlobalPreferences"
    if kind == "bool":
        expected = {"1": "true", "0": "false"}[expected]
    wrong = {"true": "false", "false": "true"}.get(expected, "wrong")
    for value, want in [(expected, 1), (wrong, 0)]:
        db.execute("INSERT INTO preferences VALUES (?, ?, 'any', '', ?)",
                   (domain, key, value))
        if db.execute(sql).fetchall() != [(want,)]:
            raise ValueError(f"{check_id}: expected {want} for {value}")
        db.execute("DELETE FROM preferences")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("table", nargs="?", type=Path, default=HERE / "osquery.tsv")
    parser.add_argument("--verify", action="store_true", help="exercise SQL in SQLite")
    args = parser.parse_args()
    rows = [line.split("\t") for line in args.table.read_text().splitlines()]
    checks = list(inventory())
    if [row[:2] for row in rows] != [[m, key] for m, key, _ in checks]:
        parser.error("inventory mismatch: expected all check IDs in source order")

    db = fixture() if args.verify else None
    counts = dict.fromkeys(MODULES, 0)
    for (module, key, rule), (_, _, source) in zip(rows, checks):
        if rule.startswith("SELECT ") and rule.endswith(" AS pass"):
            if db is not None:
                verify(db, rule, source, key)
            counts[module] += 1
        elif not re.fullmatch(r"not expressible: \S.*", rule):
            parser.error(f"{key}: expected SQL or a reason")

    for module, matched in counts.items():
        total = sum(m == module for m, _, _ in checks)
        print(f"{module}: {matched}/{total} ({matched / total:.1%})")
    matched = sum(counts.values())
    print(f"total: {matched}/{len(rows)} ({matched / len(rows):.1%})")
    print(f"distinct IDs: {len({key for _, key, _ in checks})}")


if __name__ == "__main__":
    main()
