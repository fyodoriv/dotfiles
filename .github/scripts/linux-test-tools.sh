#!/bin/bash
# Dependencies for the disposable Ubuntu test runner only.
set -euo pipefail
[[ "${RUNNER_OS:-}" == Linux && "${GITHUB_ACTIONS:-}" == true ]]
tools="$RUNNER_TEMP/linux-test-tools"
mkdir -p "$tools"
# Use the same CLI as the Homebrew formula. Report startup cost outside parallel Bats.
npm install --prefix "$tools" --no-audit --no-fund --ignore-scripts @commitlint/cli@21.3.0
ln -s "$tools/node_modules/.bin/commitlint" "$tools/commitlint"
bin/heavy-run --exclusive python3 - "$tools/commitlint" <<'PYTHON'
import os, statistics, subprocess, sys, time

samples = []
for _ in range(5):
    start = time.monotonic()
    subprocess.run([sys.argv[1], "--cwd", "git-hooks", "--config", os.path.abspath("config/commitlint.cjs")],
                   input=b"feat: add revamp fixture\n", check=True)
    samples.append((time.monotonic() - start) * 1000)
print(f"commitlint median (5 runs): {statistics.median(samples):.0f} ms")
PYTHON

# Fixture repos change HOME. Supply a fallback identity for this disposable VM.
sudo git config --system user.name "CI Fixture"
sudo git config --system user.email "fixture@example.com"
# Let each fixture HOME own its config.
echo 'XDG_CONFIG_HOME=' >> "$GITHUB_ENV"
sudo install -m 755 tests/fixtures/linux-plutil.py /usr/bin/plutil
sudo install -D -m 755 tests/fixtures/linux-plutil.py /usr/libexec/PlistBuddy
for tool in jq rg; do
  sudo ln -sf "/usr/bin/$tool" "/usr/local/bin/$tool"
done
cd "$tools"

# Some images also install a different parallel from moreutils.
# Keep the GNU version outside the system PATH used for serial tests.
if [[ -x /usr/bin/parallel ]]; then
  sudo mv /usr/bin/parallel "$tools/system-parallel"
fi
# The missing-tmux fixture restricts PATH to system directories.
if [[ -x /usr/bin/tmux ]]; then
  sudo mv /usr/bin/tmux "$tools/tmux"
fi
bash "$GITHUB_WORKSPACE/.github/scripts/ubuntu-apt.sh" download parallel
dpkg-deb -x parallel_*.deb .
ln -s "$tools/usr/bin/parallel" parallel
ln -s /usr/bin/fdfind fd
# Ubuntu multicall binaries reject a renamed argv[0].
printf '%s\n' '#!/bin/bash' 'exec /usr/bin/timeout "$@"' > gtimeout
chmod +x gtimeout
# macOS ships command as an executable as well as a shell builtin.
printf '%s\n' '#!/bin/bash' 'command "$@"' > "$tools/command"
sudo install -m 755 command /usr/bin/command
# Native dispatch checks the installed binary through this absolute path.
cat > sha256 <<'SH'
#!/bin/bash
set -eo pipefail
[[ $# == 2 && $1 == -q ]]
sha256sum < "$2" | cut -d' ' -f1
SH
sudo install -m 755 sha256 /sbin/sha256
ln -s /usr/bin/plutil plutil
printf '%s\n' '#!/bin/bash' 'set -eo pipefail' 'md5sum | cut -d" " -f1' > "$tools/md5"
chmod +x md5
# The scheduler fixture intentionally restricts PATH to system directories.
sudo install -m 755 md5 /usr/bin/md5
# Git hook shebangs use the Homebrew Bash path.
sudo mkdir -p /opt/homebrew/bin
sudo ln -sf /bin/bash /opt/homebrew/bin/bash
sudo ln -sf /usr/bin/jq /opt/homebrew/bin/jq
sudo install -m 755 gtimeout /opt/homebrew/bin/gtimeout

curl -fsSL https://github.com/twpayne/chezmoi/releases/download/v2.75.0/chezmoi_2.75.0_linux_amd64.tar.gz -o chezmoi.tar.gz
echo "b98d9f3b398399417924a8f999b36a3bad6f970d0758897f7299abf437e18f84  chezmoi.tar.gz" | sha256sum -c -
tar -xzf chezmoi.tar.gz chezmoi
curl -fsSL https://github.com/orhun/git-cliff/releases/download/v2.14.2/git-cliff-2.14.2-x86_64-unknown-linux-gnu.tar.gz -o cliff.tar.gz
echo "24f397c733add5390fdceee3a2088588ab0d5f944ce00d34cb7029b888cf2db4  cliff.tar.gz" | sha256sum -c -
tar -xzf cliff.tar.gz --strip-components=1 --wildcards '*/git-cliff'
curl -fsSL https://github.com/mvdan/sh/releases/download/v3.14.1/shfmt_v3.14.1_linux_amd64 -o shfmt
echo "76e77641faa025814b77f153b29796b8e6fa2fca03e0c76a691608b86c7ea7bf  shfmt" | sha256sum -c -
chmod +x shfmt
# The Git guard only trusts parsers at fixed paths.
sudo install -m 755 shfmt /usr/local/bin/shfmt

# Translate the BSD formats the suite uses. Leave other GNU arguments intact.
cat > "$tools/stat" <<'SH'
#!/bin/bash
if [[ $1 == -f ]]; then
  case "$2" in
    %Lp|%A|%p) format=%a ;;
    %m) format=%Y ;;
    "%m %b") format="%Y %b" ;;
    %i|%u) format=$2 ;;
    %l) format=%h ;;
    %z) format=%s ;;
    *) exec /usr/bin/stat "$@" ;;
  esac
  shift 2
  exec /usr/bin/stat -L -c "$format" "$@"
fi
exec /usr/bin/stat "$@"
SH
cat > "$tools/date" <<'SH'
#!/bin/bash
if [[ $1 == -u ]]; then
  export TZ=UTC
  shift
fi
if [[ $1 == -r && $2 =~ ^[0-9]+$ ]]; then
  exec /usr/bin/date -d "@$2" "${@:3}"
fi
if [[ $1 == -jf && $2 == "%Y-%m-%dT%H:%M:%SZ" ]]; then
  exec /usr/bin/date -d "$3" "${@:4}"
fi
if [[ $1 =~ ^-v-([0-9]+)d$ ]]; then
  shift
  exec /usr/bin/date -d "${BASH_REMATCH[1]} days ago" "$@"
fi
exec /usr/bin/date "$@"
SH
cat > "$tools/sysctl" <<'SH'
#!/bin/bash
case "$*" in
  "-n hw.memsize") awk '/^MemTotal:/ {printf "%.0f\n", $2 * 1024}' /proc/meminfo ;;
  "-n hw.ncpu") nproc ;;
  *) exec /usr/sbin/sysctl "$@" ;;
esac
SH
chmod +x stat date sysctl
echo "$tools" >> "$GITHUB_PATH"
