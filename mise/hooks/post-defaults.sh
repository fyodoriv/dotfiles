#!/bin/bash
# post-defaults hook: write and verify the macOS defaults that mise 2026.12.2
# cannot reconcile on its own, using the same /usr/bin/defaults applier path
# as lib/macos_defaults.py:
#   - 3 float keys stored as float32 (mise compares exact float64 and always
#     reports drift): autohide-time-modifier, expose-animation-duration,
#     com.apple.springing.delay
#   - keys with expand_vars ($HOME is not expanded by mise)
#   - keys in sandboxed container domains whose container directory exists
#     without a <domain>.plist (com.apple.Siri, com.apple.appstore), which
#     mise reports as unset even when cfprefsd has the value
set -euo pipefail

DOTFILES_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DATA="${DOTFILES_MACOS_DEFAULTS_JSON:-$DOTFILES_DIR/data/macos-defaults.json}"

if [ "${DOTFILES_SKIP_MACOS_DEFAULTS:-}" = "1" ] || [ "${DOTFILES_MACOS_PREFERENCES:-true}" != "true" ]; then
  exit 0
fi

python3 -I - "$DATA" <<'PY'
import json
import os
from pathlib import Path
import subprocess
import sys

FLOAT32_KEYS = {
    ("com.apple.dock", "autohide-time-modifier"),
    ("com.apple.dock", "expose-animation-duration"),
    ("NSGlobalDomain", "com.apple.springing.delay"),
}
CONTAINER_NO_PLIST_DOMAINS = {"com.apple.Siri", "com.apple.appstore"}
HOME = Path.home()


def read(domain, key, current):
    cmd = ["defaults"] + (["-currentHost"] if current else []) + ["read", domain, key]
    res = subprocess.run(cmd, capture_output=True, text=True)
    return None if res.returncode else res.stdout.rstrip("\n")


def matches(kind, want, got):
    if got is None:
        return False
    if kind == "float":
        try:
            return abs(float(got) - float(want)) < 1e-6
        except ValueError:
            return False
    if kind == "bool":
        return got.lower() in (("1", "true", "yes") if want else ("0", "false", "no"))
    return got == str(want)


failures = []
written = 0
for row in json.loads(Path(sys.argv[1]).read_text()):
    domain, key, kind = row["domain"], row["key"], row["type"]
    pair = (domain, key)
    container_plist = HOME / "Library/Containers" / domain / "Data/Library/Preferences" / f"{domain}.plist"
    container_gap = (HOME / "Library/Containers" / domain).is_dir() and not container_plist.is_file()
    if pair not in FLOAT32_KEYS and not row.get("expand_vars") and domain not in CONTAINER_NO_PLIST_DOMAINS and not container_gap:
        continue
    value = row["value"]
    if row.get("expand_vars") and isinstance(value, str):
        value = value.replace("$HOME", str(HOME))
    current = bool(row.get("currenthost"))
    if matches(kind, value, read(domain, key, current)):
        continue
    flag = {"bool": "-bool", "int": "-int", "float": "-float", "string": "-string"}[kind]
    arg = value if isinstance(value, str) else json.dumps(value)
    cmd = ["defaults"] + (["-currentHost"] if current else []) + ["write", domain, key, flag, arg]
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode or not matches(kind, value, read(domain, key, current)):
        failures.append(f"{domain} {key}: {res.stderr.strip() or 'value did not stick'}")
    else:
        written += 1

if failures:
    for failure in failures:
        print(f"post-defaults: {failure}", file=sys.stderr)
    sys.exit(1)
print(f"post-defaults: {written} hook-managed default(s) reconciled")
PY
