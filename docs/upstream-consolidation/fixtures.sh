#!/bin/bash
# Pinned, isolated fixtures F1-F4 for docs/upstream-consolidation.md.
# Downloads pinned pueue and osquery into a temp folder, checks sha256, and
# runs every case under a throwaway HOME. The real HOME is read by F1 only.
# Usage: bash docs/upstream-consolidation/fixtures.sh   (Apple Silicon Mac)
set -u
FX=$(mktemp -d "${TMPDIR:-/tmp}/upstream-fx.XXXX")
# macOS caps socket paths at 104 bytes and $TMPDIR is long, so the pueue
# runtime dir uses a short /tmp path. It is removed at the end.
PQRUN=$(mktemp -d /tmp/pq.XXXX)
say() { printf '\n### %s\n' "$*"; }
fetch() { # url sha256 dest
  curl -fsSL -o "$3" "$1" || { echo "download failed: $1"; exit 1; }
  echo "$2  $3" | shasum -a 256 -c - >/dev/null || { echo "sha256 mismatch: $3"; exit 1; }
}

PUEUE_URL=https://github.com/Nukesor/pueue/releases/download/v4.0.5
fetch "$PUEUE_URL/pueue-aarch64-apple-darwin" 7b3bedb2ea9903250a741eb41fba29c6e5a066b34ae34d43eefaeb9713585c45 "$FX/pueue"
fetch "$PUEUE_URL/pueued-aarch64-apple-darwin" 18c377cdccb7714c5545d90cf18fcc592b17ae15d5900fe8dab2f8ca9288d6f1 "$FX/pueued"
chmod +x "$FX/pueue" "$FX/pueued"
fetch https://github.com/osquery/osquery/releases/download/5.24.1/osquery-5.24.1_1.macos_arm64.tar.gz \
  318c722ac8a968e8bbdce2c325542e61a8bb1448dbaa374e4fe2f4048d357b3d "$FX/osq.tgz"
mkdir -p "$FX/osq" && tar -xzf "$FX/osq.tgz" -C "$FX/osq"
# osqueryi is a symlink to an absolute install path; call the binary in shell mode.
osq() { "$FX/osq/opt/osquery/lib/osquery.app/Contents/MacOS/osqueryd" -S --json "$1"; }

say "F1 osquery 5.24.1: doctor-style checks, read-only"
osq "select count(*) as dotfiles_jobs from launchd where label like 'com.dotfiles.%' and path like '%/LaunchAgents/%';"
osq "select domain,key,value from preferences where domain='com.apple.dock' and key in ('autohide','tilesize');"
osq "select name,version from homebrew_packages where name in ('chezmoi','starship','atuin') order by name;"
say "F1 negative: a missing job is a 0 row, not an error"
osq "select count(*) as present from launchd where label='com.example.not-installed';"; echo "exit=$?"

say "F2 pueue 4.0.5: slot limit"
printf 'shared:\n  pueue_directory: %s/pq\n  runtime_directory: %s\n  use_unix_socket: true\nclient: {}\ndaemon: {}\n' "$FX" "$PQRUN" > "$FX/pueue.yml"
P() { "$FX/pueue" -c "$FX/pueue.yml" "$@"; }
states() { P status --json | python3 -I -c 'import json,sys
d=json.load(sys.stdin)
print(sorted((t["label"], next(iter(t["status"])) if isinstance(t["status"], dict) else t["status"]) for t in d["tasks"].values()))'; }
"$FX/pueued" -c "$FX/pueue.yml" -d >/dev/null 2>&1; sleep 1
P group add heavy >/dev/null; P parallel 2 -g heavy >/dev/null
for i in 1 2 3 4; do P add -g heavy -l "job$i" -- sleep 30 >/dev/null; done
sleep 1; states
P kill --all >/dev/null; P shutdown >/dev/null 2>&1; sleep 1

say "F2 negative: daemon crash while a task runs (fresh daemon and state)"
# kill --all pauses the groups, so the crash case gets its own daemon.
printf 'shared:\n  pueue_directory: %s/pq-crash\n  runtime_directory: %s\n  use_unix_socket: true\nclient: {}\ndaemon: {}\n' "$FX" "$PQRUN" > "$FX/pueue.yml"
"$FX/pueued" -c "$FX/pueue.yml" -d >/dev/null 2>&1; sleep 1
P parallel 1 >/dev/null   # one slot: a second job must wait while the first runs
P add -l crashprobe -- "echo \$\$ > $FX/orphan.pid; sleep 6; touch $FX/finished" >/dev/null; sleep 1
echo "before crash: $(states)"
kill -9 "$(cat "$PQRUN/pueue.pid")"; sleep 1
"$FX/pueued" -c "$FX/pueue.yml" -d >/dev/null 2>&1; sleep 1
echo "after restart: $(states)"
P add -l second -- sleep 3 >/dev/null; sleep 1
orphan=$(cat "$FX/orphan.pid")
if kill -0 "$orphan" 2>/dev/null; then alive=yes; else alive=no; fi
echo "slot check: orphan pid $orphan alive=$alive, queue: $(states)"
case "$alive $(states)" in
  "yes "*"'second', 'Running'"*) echo "RESULT: over-admission: 'second' runs while the orphan still holds the only slot" ;;
  *) echo "RESULT: no over-admission observed" ;;
esac
sleep 6
[ -e "$FX/finished" ] && echo "RESULT: the orphaned command kept running and finished" || echo "RESULT: the command was stopped"
P shutdown >/dev/null 2>&1

say "F3 chezmoi $(chezmoi --version | cut -d, -f1): layering, overrides, backup"
H="$FX/home"; S="$FX/src"; mkdir -p "$H" "$S/.chezmoidata"
export HOME="$H" XDG_CONFIG_HOME="$H/.config" XDG_DATA_HOME="$H/.local/share" XDG_CACHE_HOME="$H/.cache" XDG_STATE_HOME="$H/.local/state"
printf 'editor: vim\nshell:\n  theme: base\n  history: 1000\n' > "$S/.chezmoidata/00-base.yaml"
printf 'shell:\n  theme: company\nproxy: http://proxy.example.com\n' > "$S/.chezmoidata/50-company.yaml"
printf '# theme={{ .shell.theme }} history={{ .shell.history }} editor={{ .editor }}\n{{ if hasKey . "proxy" }}export HTTPS_PROXY={{ .proxy }}{{ end }}\n' > "$S/dot_zshrc.tmpl"
chezmoi --source "$S" --destination "$H" apply --force; echo "apply exit=$?"; cat "$H/.zshrc"
say "F3 machine override in the local chezmoi config"
mkdir -p "$H/.config/chezmoi"; printf '[data.shell]\n  theme = "personal"\n' > "$H/.config/chezmoi/chezmoi.toml"
chezmoi --source "$S" --destination "$H" apply --force; head -1 "$H/.zshrc"
say "F3 negative A: a company external writes the same target as the base"
mkdir -p "$FX/ext"; printf 'company zshrc\n' > "$FX/ext/zshrc"
printf '[".zshrc"]\n  type = "file"\n  url = "file://%s/ext/zshrc"\n' "$FX" > "$S/.chezmoiexternal.toml"
chezmoi --source "$S" --destination "$H" apply --force 2>&1 | tail -1; echo "exit=${PIPESTATUS[0]}"
rm "$S/.chezmoiexternal.toml"
say "F3 negative B: is a hand-edited file backed up before overwrite?"
printf 'hand edit\n' > "$H/.zshrc"
find "$H" -type f | sort > "$FX/before.txt"
chezmoi --source "$S" --destination "$H" apply --force
find "$H" -type f | sort > "$FX/after.txt"
# Any new file anywhere under the scratch HOME (XDG dirs included) would be a backup.
new_files=$(comm -13 "$FX/before.txt" "$FX/after.txt")
echo "new files after apply: ${new_files:-none}"
grep -q 'hand edit' "$H/.zshrc" && echo "hand edit kept" || echo "hand edit overwritten"

say "F4 topgrade $(topgrade --version | cut -d' ' -f2): dry run, brew formulas only"
printf '[misc]\nassume_yes = true\nno_retry = true\nonly = ["brew_formula"]\n' > "$FX/topgrade.toml"
topgrade --config "$FX/topgrade.toml" --dry-run 2>&1 | grep -E 'Dry running|Brew'; echo "exit=${PIPESTATUS[0]}"

rm -rf "$PQRUN"
echo; echo "fixture dir (safe to delete): $FX"
