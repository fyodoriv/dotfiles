#!/bin/bash
# Read metadata only. Never start Orca, run a hook or open the runtime file.
_orca_hooks_once() {
  local summary
  summary="$(bash "$DOTFILES_DIR/bin/orca-hook-check" --no-probe)" || return 1
  [[ "$summary" == "ok claude: "[1-9]*$'\n'"ok codex: "[1-9]* ]]
}

_orca_cli_available() {
  local cli
  cli="$(type -P orca)" && [ -f "$cli" ] && [ -x "$cli" ]
}

_orca_doctor() {
  local app="${DOTFILES_ORCA_APP:-/Applications/Orca.app}"
  local version="" runtime="" trust="" metadata
  if ! $LIST_MODE; then
    [ -d "$app" ] || return 0
    # Parse plist and TOML in one process. Only a version and fixed status
    # words cross back to the shell. Config errors can contain private text.
    metadata="$(python3 -I - "$app" "${CODEX_HOME:-$HOME/.codex}" \
      "${DOTFILES_ORCA_WORKSPACES_DIR:-$HOME/orca/workspaces}" 2>/dev/null <<'PY'
import plistlib
import re
import stat
import sys
from pathlib import Path
from xml.parsers.expat import ExpatError

app, codex, root = map(Path, sys.argv[1:])
version = "unknown"
try:
    with (app / "Contents/Info.plist").open("rb") as stream:
        value = plistlib.load(stream).get("CFBundleShortVersionString")
    if isinstance(value, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,3}", value):
        version = value
except (OSError, ValueError, AttributeError, ExpatError, plistlib.InvalidFileException):
    pass

runtime = "unsafe"
try:
    mode = (Path.home() / "Library/Application Support/orca/orca-runtime.json").lstat().st_mode
    if stat.S_ISREG(mode) and stat.S_IMODE(mode) == 0o600:
        runtime = "ok"
except FileNotFoundError:
    runtime = "missing"
except OSError:
    pass


def trusted(path, projects):
    entry = projects.get(str(path))
    if entry is None and (path / ".git").is_file():
        # Linked worktree: gitdir points to <checkout>/.git/worktrees/<id>.
        with (path / ".git").open() as stream:
            line = stream.readline(4096).strip()
        if line.startswith("gitdir: "):
            gitdir = path / line[8:]
            if gitdir.parent.name == "worktrees" and gitdir.parent.parent.name == ".git":
                entry = projects.get(str(gitdir.parents[2].resolve()))
    return isinstance(entry, dict) and entry.get("trust_level") == "trusted"


trust = "unknown"
try:
    import tomllib
    with (codex / "config.toml").open("rb") as stream:
        projects = tomllib.load(stream).get("projects", {})
    workspaces = [p for p in root.glob("*/*") if p.is_dir()]
    if all(trusted(p, projects) for p in workspaces or [root]):
        trust = "ok"
except (ImportError, OSError, ValueError, AttributeError, RuntimeError):
    pass
print(version, runtime, trust)
PY
    )" || metadata=""
    read -r version runtime trust <<< "$metadata"
  fi

  if ! $LIST_MODE && [ -z "$version" ]; then
    check_not_checked "orca.version" "Orca version not checked (Python 3 could not read metadata)"
  else
    check_advisory "orca.version" "Orca app version ${version:-unknown}" \
      '[ "$version" != unknown ]' \
      "Reinstall Orca if its app version is missing from Info.plist."
  fi
  check_advisory "orca.cli" "Orca CLI on PATH" "_orca_cli_available" \
    'Add the Orca app Contents/Resources/bin directory to PATH and reopen the shell.'
  check_advisory "orca.hooks" "One Orca hook per registered event in Claude and Codex" \
    "_orca_hooks_once" "Run orca-hook-check --no-probe, then restore missing hooks or remove duplicates in Orca settings."
  if ! $LIST_MODE && [ -z "$runtime" ]; then
    check_not_checked "orca.runtime" "Orca permissions not checked (Python 3 could not read metadata)"
  elif [ "$runtime" = missing ]; then
    check_not_checked "orca.runtime" "Orca runtime permissions not checked (no runtime file, start Orca and retry)"
  else
    check_advisory "orca.runtime" "Orca runtime file has mode 600" '[ "$runtime" = ok ]' \
      'Verify the file is not a symlink, then run chmod 600 "$HOME/Library/Application Support/orca/orca-runtime.json".'
  fi
  if ! $LIST_MODE && [ -z "$trust" ]; then
    check_not_checked "orca.trust" "Codex trust not checked (Python 3 could not read metadata)"
  else
    check_advisory "orca.trust" "Codex trusts the Orca workspaces" '[ "$trust" = ok ]' \
      "Review each workspace in Codex and approve only projects you trust. Check config.toml with Python 3.11 or later."
  fi
}
_orca_doctor
