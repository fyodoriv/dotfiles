#!/bin/bash
# Codex health only. agentbrew owns the agent's config and hook files.
# An explicit AI opt-out does not install or diagnose a never-installed CLI.
# A broken existing link still needs diagnosis, even after the setting changes.
if ! command -v codex >/dev/null 2>&1 \
    && [ ! -e "$HOME/.local/bin/codex" ] && [ ! -L "$HOME/.local/bin/codex" ]; then
  _codex_enabled="$(chezmoi execute-template '{{ .use_ai_tools }}' 2>/dev/null || echo unknown)"
  if { [ "${DOTFILES_PROFILE:-full}" != full ] && [ ! -d "$HOME/.codex" ]; } \
      || [ "$_codex_enabled" = false ]; then
    unset _codex_enabled
    return 0 2>/dev/null || exit 0
  fi
  unset _codex_enabled
fi

_codex_cli_available() {
  local executable
  executable="$(command -v codex)" && [ -f "$executable" ] && [ -x "$executable" ]
}
_codex_cli_works() {
  _codex_version="$(codex --version 2>/dev/null)" || { _codex_version=""; return 1; }
}
_codex_no_update() {
  [ -n "$_codex_version" ] || return 0
  case "${npm_config_offline:-${NPM_CONFIG_OFFLINE:-}}" in true|1) return 0 ;; esac
  # Only a confirmed newer stable release warrants an upgrade hint.
  local update
  update="$(python3 - "$_codex_version" <<'PY'
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile
import time

def version(text):
    if re.fullmatch(r"[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}", text):
        return tuple(map(int, text.split(".")))

installed = version(sys.argv[1].removeprefix("codex-cli ").strip())
if not installed:
    sys.exit(0)

cache = Path(os.getenv("XDG_CACHE_HOME") or Path.home() / ".cache") / "dotfiles/codex-latest"
latest = None
try:
    if 0 <= time.time() - cache.stat().st_mtime < 6 * 3600:
        latest = version(cache.read_text().strip())
except (OSError, UnicodeError):
    pass

if not latest:
    try:
        result = subprocess.run(["npm", "view", "@openai/codex", "version"],
                                capture_output=True, text=True, timeout=0.7, check=True)
    except (OSError, subprocess.SubprocessError, UnicodeError):
        sys.exit(0)
    text = result.stdout.strip()
    latest = version(text)
    if not latest:
        sys.exit(0)
    try:
        cache.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=cache.parent, mode="w", delete=False) as tmp:
            tmp.write(text)
        os.replace(tmp.name, cache)
    except OSError:
        pass

if installed < latest:
    print("outdated")
PY
  )" || return 0
  [ "$update" != outdated ]
}
_codex_login_ok() {
  python3 - <<'PYCODE'
import subprocess
import sys
try:
    result = subprocess.run(["codex", "login", "status"], timeout=2,
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    sys.exit(result.returncode)
except (OSError, subprocess.TimeoutExpired):
    sys.exit(1)
PYCODE
}
_codex_config_check() {
  local config="$HOME/.codex/config.toml"
  if [ "$1" = network_proxy ]; then
    config="${CODEX_HOME:-$HOME/.codex}/config.toml"
  fi
  python3 - "$config" "$1" <<'PY'
import os
import sys
import tomllib

try:
    with open(sys.argv[1], "rb") as config_file:
        config = tomllib.load(config_file)
except (OSError, ValueError):
    sys.exit(1)
if sys.argv[2] == "paths":
    def paths_exist(value):
        if isinstance(value, dict):
            for key, item in value.items():
                if key == "CODEX_CLI_PATH":
                    if not isinstance(item, str):
                        return False
                    executable = os.path.expanduser(item)
                    if not os.path.isfile(executable) or not os.access(executable, os.X_OK):
                        return False
                elif not paths_exist(item):
                    return False
        elif isinstance(value, list):
            return all(paths_exist(item) for item in value)
        return True
    sys.exit(0 if paths_exist(config) else 1)
if sys.argv[2] == "network_proxy":
    features = config.get("features", {})
    configured = isinstance(features, dict) and "network_proxy" in features
    sys.exit(0 if configured else 1)
if sys.argv[2] == "agent_access":
    # Without these, Codex agent threads get a sandbox with no network,
    # so npm, curl, and git fetch or push fail.
    workspace = config.get("sandbox_workspace_write", {})
    full = config.get("sandbox_mode") == "danger-full-access"
    sys.exit(0 if full or workspace.get("network_access") is True else 1)
PY
}

check "codex.installed" "Codex CLI executable found" \
  "_codex_cli_available" "bash '$DOTFILES_DIR/bin/dotfiles-install-codex'"
check "codex.local_bin" "Codex CLI available in ~/.local/bin for GUI apps" \
  "[ -x \"\$HOME/.local/bin/codex\" ]" "bash '$DOTFILES_DIR/bin/dotfiles-install-codex'"
if [ "${DOTFILES_DOCTOR_FULL:-false}" = true ] || [ "${LIST_MODE:-false}" = true ]; then
  _codex_version=""
  check "codex.version" "Codex CLI runs (codex --version)" \
    "_codex_cli_works" "bash '$DOTFILES_DIR/bin/dotfiles-install-codex'"
  check_advisory "codex.update" "Codex CLI version check against npm latest" \
    "_codex_no_update" "dotfiles-install-codex --upgrade"
  unset _codex_version
  check_advisory "codex.login" "Codex CLI signed in (codex login status)" \
    "_codex_login_ok" "codex login"
fi
check "codex.config_valid" "Codex config.toml parses (Python 3.11+ tomllib)" \
  "_codex_config_check parse" ""
check "codex.cli_paths" "CODEX_CLI_PATH entries point to executable files" \
  "_codex_config_check paths" ""
check_advisory "codex.agent_access" "Codex agents can reach the network (sandbox_mode or network_access)" \
  "_codex_config_check agent_access" \
  "add 'sandbox_mode = \"danger-full-access\"' or '[sandbox_workspace_write] network_access = true' to ~/.codex/config.toml"
check_advisory "codex.network_proxy" "ChatGPT Work network proxy has an explicit setting" \
  "_codex_config_check network_proxy" \
  "if you use ChatGPT Work and DNS fails, run 'codex features enable network_proxy' and restart the app"
check "codex.hooks_writable" "Codex hooks.json writable, or its parent writable when absent" \
  "if [ -e \"\$HOME/.codex/hooks.json\" ]; then [ -w \"\$HOME/.codex/hooks.json\" ]; else [ -w \"\$HOME/.codex\" ]; fi" ""
check_advisory "codex.app" "ChatGPT.app installed (Codex GUI host)" \
  "[ -d \"\${DOTFILES_CODEX_APP_DIR:-/Applications/ChatGPT.app}\" ] || [ -d \"\$HOME/Applications/ChatGPT.app\" ]" \
  "brew install --cask chatgpt"
