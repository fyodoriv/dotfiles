#!/bin/bash
# Wire agent-hooks/kimi-orca-goal-guard.sh into ~/.kimi-code/config.toml as a
# PreToolUse hook, inside its own marked block so Orca's managed hook block and
# every user setting stay untouched. Idempotent; --check verifies without writing.
set -euo pipefail

mode="${1:-apply}"
if [ "$mode" != "apply" ] && [ "$mode" != "--check" ]; then
  echo "usage: $0 [--check]" >&2
  exit 64
fi

kimi_home="${KIMI_CODE_HOME:-$HOME/.kimi-code}"
config="$kimi_home/config.toml"
hook="$HOME/.config/dotfiles/hooks/kimi-orca-goal-guard.sh"

[ -f "$config" ] || exit 0

rc=0
python3 - "$config" "$hook" "$mode" <<'PY' || rc=$?
import os
import re
import sys
import tempfile

try:
    import tomllib
except ImportError:
    tomllib = None

config_path, hook_path, mode = sys.argv[1], sys.argv[2], sys.argv[3]
# Write to the real target of a link, so the person's link stays.
config_path = os.path.realpath(config_path)
begin = "# >>> dotfiles-kimi-orca-goal-guard (managed by dotfiles; do not edit) >>>"
end = "# <<< dotfiles-kimi-orca-goal-guard <<<"
raw_command = f'/bin/bash "{hook_path}"'
toml_command = raw_command.replace("\\", "\\\\").replace('"', '\\"')
block = "\n".join([
    begin,
    "[[hooks]]",
    'event = "PreToolUse"',
    'matcher = "^(CreateGoal|UpdateGoal)$"',
    f'command = "{toml_command}"',
    "timeout = 5",
    end,
])

with open(config_path, "r", encoding="utf-8") as f:
    original = f.read()

if tomllib is not None:
    try:
        tomllib.loads(original)
    except ValueError as exc:
        print(f"⚠ Kimi config.toml is not valid TOML ({exc}); leaving it untouched", file=sys.stderr)
        sys.exit(1)

pattern = re.compile(
    r"(?ms)^[ \t]*" + re.escape(begin) + r".*?^[ \t]*" + re.escape(end) + r"[ \t]*(?:\n|$)"
)
matches = list(pattern.finditer(original))
if mode == "--check":
    if len(matches) != 1 or matches[0].group(0).strip() != block:
        sys.exit(1)
    if not (os.path.isfile(hook_path) and os.access(hook_path, os.X_OK)):
        sys.exit(1)
    sys.exit(0)

if len(matches) == 1 and matches[0].group(0).strip() == block:
    sys.exit(0)

if matches:
    seen = 0
    def replace_block(_match):
        global seen
        seen += 1
        return block + "\n" if seen == 1 else ""
    updated = pattern.sub(replace_block, original)
else:
    # An empty `hooks = []` line blocks [[hooks]] tables and holds nothing, so
    # drop it. Only the lines before the first table header are top level. With
    # a multi-line string there, the line may be text, so nothing is removed.
    header = re.search(r"(?m)^[ \t]*\[\[?[^\[\]\n]*\]\]?[ \t]*(?:#.*)?$", original)
    top = header.start() if header else len(original)
    head = original[:top]
    if '"""' not in head and "'''" not in head:
        empty = r"(?m)^[ \t]*hooks[ \t]*=[ \t]*\[[ \t]*\][ \t]*(?:#.*)?(?:\n|$)"
        head = re.sub(empty, "", head, count=1)
    base = head + original[top:]
    sep = "" if base.endswith("\n") or not base else "\n"
    updated = base + sep + "\n" + block + "\n"

# [[hooks]] tables cannot extend a `hooks =` value. Python before 3.11 has no
# tomllib, so there a top-level `hooks =` line counts as one.
if tomllib is not None:
    try:
        tomllib.loads(updated)
        inline = False
    except ValueError:
        inline = True
else:
    inline = not matches and re.search(r"(?m)^[ \t]*[\"']?hooks[\"']?[ \t]*=", head) is not None
if inline:
    # Exit 3: warn, change nothing, and let the apply go on.
    print(f"⚠ {sys.argv[1]} sets hooks inline, so the goal guard was not added. "
          "Change hooks to [[hooks]] tables, then run dotfiles apply.", file=sys.stderr)
    sys.exit(3)

fd, tmp = tempfile.mkstemp(dir=os.path.dirname(config_path), prefix=".config.toml.")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(updated)
    os.chmod(tmp, os.stat(config_path).st_mode & 0o777)
    os.replace(tmp, config_path)
except BaseException:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
PY

[ "$rc" -ne 3 ] || exit 0
[ "$rc" -eq 0 ] || exit "$rc"

if [ "$mode" = "apply" ]; then
  echo "✓ Kimi Orca goal guard wired in $config"
fi
