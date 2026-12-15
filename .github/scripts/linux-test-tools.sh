#!/bin/bash
# Dependencies for the disposable Ubuntu test runner only.
set -euo pipefail
[[ "${RUNNER_OS:-}" == Linux && "${GITHUB_ACTIONS:-}" == true ]]
tools="$RUNNER_TEMP/linux-test-tools"
mkdir -p "$tools"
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
apt-get download parallel
dpkg-deb -x parallel_*.deb .
ln -s "$tools/usr/bin/parallel" parallel
ln -s /usr/bin/fdfind fd
ln -s /usr/bin/timeout gtimeout
ln -s /usr/bin/plutil plutil
printf '%s\n' '#!/bin/bash' 'set -eo pipefail' 'md5sum | cut -d" " -f1' > "$tools/md5"
chmod +x md5
# The scheduler fixture intentionally restricts PATH to system directories.
sudo install -m 755 md5 /usr/bin/md5
# Git hook shebangs use the Homebrew Bash path.
sudo mkdir -p /opt/homebrew/bin
sudo ln -sf /bin/bash /opt/homebrew/bin/bash

curl -fsSL https://github.com/twpayne/chezmoi/releases/download/v2.75.0/chezmoi_2.75.0_linux_amd64.tar.gz -o chezmoi.tar.gz
echo "b98d9f3b398399417924a8f999b36a3bad6f970d0758897f7299abf437e18f84  chezmoi.tar.gz" | sha256sum -c -
tar -xzf chezmoi.tar.gz chezmoi
curl -fsSL https://github.com/orhun/git-cliff/releases/download/v2.14.2/git-cliff-2.14.2-x86_64-unknown-linux-gnu.tar.gz -o cliff.tar.gz
echo "24f397c733add5390fdceee3a2088588ab0d5f944ce00d34cb7029b888cf2db4  cliff.tar.gz" | sha256sum -c -
tar -xzf cliff.tar.gz --strip-components=1 --wildcards '*/git-cliff'
curl -fsSL https://github.com/mvdan/sh/releases/download/v3.14.1/shfmt_v3.14.1_linux_amd64 -o shfmt
echo "76e77641faa025814b77f153b29796b8e6fa2fca03e0c76a691608b86c7ea7bf  shfmt" | sha256sum -c -
chmod +x shfmt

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
