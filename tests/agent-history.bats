#!/usr/bin/env bats
# bin/agent-history moves only old transcripts that agentsview holds, and
# never loses or prints session text. All sessions here are synthetic.

load test_helper

SCRIPT="$BATS_TEST_DIRNAME/../bin/agent-history"

setup() {
  TEST_DIR="$(cd "$(mktemp -d)" && pwd -P)"
  export HOME="$TEST_DIR/home"
  export CLAUDE_PROJECTS_DIR="$TEST_DIR/projects" AGENTSVIEW_DATA_DIR="$TEST_DIR/agentsview"
  export AGENT_HISTORY_ARCHIVE_DIR="$TEST_DIR/archive"
  PROJECT="$CLAUDE_PROJECTS_DIR/-secret-project"
  PACKS="$AGENT_HISTORY_ARCHIVE_DIR"
  mkdir -p "$HOME" "$PROJECT" "$AGENTSVIEW_DATA_DIR"
  mkdir -p "$TEST_DIR/bin"
  export PATH="$TEST_DIR/bin:$PATH"
  printf '%s\n' '#!/bin/sh' 'printf "p123\\0\\nf3\\0D0x1\\0i1\\0\\n"' > "$TEST_DIR/bin/lsof"
  chmod +x "$TEST_DIR/bin/lsof"
}

teardown() { rm -rf "$TEST_DIR"; }

# _session <name> [touch stamp] — a synthetic transcript, old unless stamped.
_session() {
  mkdir -p "$(dirname "$PROJECT/$1.jsonl")"
  printf 'private words of %s\n' "$1" > "$PROJECT/$1.jsonl"
  [ "${2:-}" = new ] || touch -t 202001010000 "$PROJECT/$1.jsonl"
}

# _index <name>... — put these transcripts in a WAL-mode index, closed cleanly
# as a stopped agentsview leaves it.
_index() {
  /usr/bin/python3 - "$AGENTSVIEW_DATA_DIR/sessions.db" "$PROJECT" "$@" <<'PY'
import os, sqlite3, sys
database, project, *names = sys.argv[1:]
db = sqlite3.connect(database)
db.execute("pragma journal_mode=wal")
db.execute("create table sessions (file_path text, file_size integer, deleted_at text)")
for name in names:
    path = os.path.join(project, name + ".jsonl")
    db.execute("insert into sessions values (?, ?, null)", (path, os.path.getsize(path)))
db.commit()
db.close()
PY
}

# _apply_patched — run `agent-history --apply` after the Python on stdin, which
# can replace functions to force a failure or to record calls.
_apply_patched() {
  cat > "$TEST_DIR/patch.py"
  run /usr/bin/python3 - "$SCRIPT" "$TEST_DIR/patch.py" "${1:---apply}" <<'PY'
import atexit, errno, importlib.machinery, os, sys, types
loader = importlib.machinery.SourceFileLoader("agent_history", sys.argv[1])
module = types.ModuleType(loader.name)
loader.exec_module(module)
exec(open(sys.argv[2]).read())
sys.argv = ["agent-history"] + sys.argv[3:]
sys.exit(module.main())
PY
}

# _count <suffix> — how many files in the pack folder end so.
_count() { find "$PACKS" -name "*$1" 2>/dev/null | wc -l | tr -d ' '; }

@test "the default is a dry run that changes nothing and names nothing" {
  _session alpha
  _index alpha
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry run, nothing changes"* ]]
  [[ "$output" == *"rule (14 days) moves: 1 file(s)"* ]]
  [[ "$output" == *"packs keep "*"measured on a sample"* ]]
  [[ "$output" == *"expected total after: "* ]]
  [[ "$output" != *alpha* && "$output" != *secret-project* && "$output" != *"private words"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "apply joins old sessions into one pack and restore gives one back" {
  _session alpha
  _session beta
  _index alpha beta
  cp -p "$PROJECT/beta.jsonl" "$TEST_DIR/original"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"moved: 2 file(s)"* ]]
  [ ! -e "$PROJECT/alpha.jsonl" ] && [ ! -e "$PROJECT/beta.jsonl" ]
  [ "$(_count .zst)" -eq 1 ] && [ "$(_count .index.json)" -eq 1 ]
  run "$SCRIPT" --restore beta
  [ "$status" -eq 0 ]
  [[ "$output" == *"restored 1 of 1 file(s)"* ]]
  cmp "$PROJECT/beta.jsonl" "$TEST_DIR/original"
  [ ! -e "$PROJECT/alpha.jsonl" ]
  # The time is "now", so the next run leaves the restored session.
  [ -n "$(find "$PROJECT/beta.jsonl" -mmin -5)" ]
}

@test "restore brings the subagent files of a session" {
  _session alpha
  _session alpha/subagents/agent-1
  _index alpha alpha/subagents/agent-1
  "$SCRIPT" --apply
  rm -rf "$PROJECT/alpha"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"restored 2 of 2 file(s)"* ]]
  [ -f "$PROJECT/alpha.jsonl" ] && [ -f "$PROJECT/alpha/subagents/agent-1.jsonl" ]
}

@test "restore never overwrites a file" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  echo "newer words" > "$PROJECT/alpha.jsonl"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"nothing restored"* ]]
  [ "$(cat "$PROJECT/alpha.jsonl")" = "newer words" ]
}

# _pack_again <name> <stamp> — index what is at the path now and pack it.
_pack_again() {
  touch -t "$2" "$PROJECT/$1.jsonl"
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index "$1"
  "$SCRIPT" --apply
}

@test "restore takes the newest copy of a session that was packed twice" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  "$SCRIPT" --restore alpha
  echo more >> "$PROJECT/alpha.jsonl"
  _pack_again alpha 202001020000
  [ "$(_count .zst)" -eq 2 ]
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  grep -qx more "$PROJECT/alpha.jsonl"
  # The older copy is inside the newest one, so nothing lies beside it.
  [ "$(find "$PROJECT" -name '*.older-*' | wc -l | tr -d ' ')" -eq 0 ]
}

@test "a later fragment does not hide the full session" {
  _session alpha
  _index alpha
  cp "$PROJECT/alpha.jsonl" "$TEST_DIR/full"
  "$SCRIPT" --apply
  echo "late line" > "$PROJECT/alpha.jsonl"
  _pack_again alpha 202001020000
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 older copy(ies) with other content"* ]]
  [ "$(cat "$PROJECT/alpha.jsonl")" = "late line" ]
  cmp "$PROJECT"/alpha.jsonl.older-* "$TEST_DIR/full"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"already there: 2"* ]]
}

@test "a restore that stopped half way can be run again" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  _session alpha/subagents/agent-1
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index alpha/subagents/agent-1
  "$SCRIPT" --apply
  local packs=("$PACKS"/*.zst)
  cp "${packs[1]}" "$TEST_DIR/good"
  echo broken > "${packs[1]}"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"restored 1 of 2 file(s)"* ]]
  cp "$TEST_DIR/good" "${packs[1]}"
  : > "$PROJECT/.agent-history-killed.partial"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"restored 1 of 2 file(s); already there: 1"* ]]
  [ -f "$PROJECT/alpha.jsonl" ] && [ -f "$PROJECT/alpha/subagents/agent-1.jsonl" ]
  [ ! -e "$PROJECT/.agent-history-killed.partial" ]
}

@test "a damaged newest index is an error, not a silent old copy" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  "$SCRIPT" --restore alpha
  echo more >> "$PROJECT/alpha.jsonl"
  _pack_again alpha 202001020000
  local indexes=("$PACKS"/*.index.json)
  echo broken > "${indexes[1]}"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"can be old"* ]]
}

@test "an index entry that leads out of the projects folder writes nothing" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  for index in "$PACKS"/*.index.json; do
    sed -i.bak 's|-secret-project/alpha.jsonl|../../escaped/alpha.jsonl|' "$index"
  done
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_DIR/../escaped" ] && [ ! -e "$TEST_DIR/escaped" ]
}

@test "a folder name is not a session id" {
  _session alpha/subagents/agent-1
  _index alpha/subagents/agent-1
  "$SCRIPT" --apply
  run "$SCRIPT" --restore subagents
  [ "$status" -eq 1 ]
  [[ "$output" == *"no packed session with that id"* ]]
}

@test "restore keeps the file mode" {
  _session alpha
  chmod 644 "$PROJECT/alpha.jsonl"
  _index alpha
  "$SCRIPT" --apply
  "$SCRIPT" --restore alpha
  [ -n "$(find "$PROJECT/alpha.jsonl" -perm 644)" ]
}

@test "a damaged pack restores nothing" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  for pack in "$PACKS"/*.zst; do echo broken > "$pack"; done
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"restored 0 of 1 file(s)"* ]]
  [ "$(find "$PROJECT" -type f | wc -l | tr -d ' ')" -eq 0 ]
}

@test "apply keeps new, unindexed, grown and trashed transcripts" {
  _session recent new
  _session unknown
  _session grown
  _session trashed
  _index recent grown trashed
  echo more >> "$PROJECT/grown.jsonl"
  touch -t 202001010000 "$PROJECT/grown.jsonl"
  /usr/bin/python3 -c 'import sqlite3,sys
db = sqlite3.connect(sys.argv[1])
db.execute("update sessions set deleted_at = ? where file_path like ?", ("x", "%trashed.jsonl"))
db.commit()' "$AGENTSVIEW_DATA_DIR/sessions.db"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"moved: 0 file(s)"* ]]
  [[ "$output" == *"kept, not in agentsview at this size: 3 file(s)"* ]]
  [ -f "$PROJECT/recent.jsonl" ]
  [ -f "$PROJECT/unknown.jsonl" ]
  [ -f "$PROJECT/grown.jsonl" ]
  [ -f "$PROJECT/trashed.jsonl" ]
}

@test "a small pack size makes several packs" {
  _session alpha
  _session beta
  _index alpha beta
  AGENT_HISTORY_PACK_BYTES=1 run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ "$(_count .zst)" -eq 2 ]
}

@test "a pack that lost a byte keeps the originals and leaves no pack" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
module.feed = lambda pipe, block: pipe.write(block[:-1])
PY
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed and kept: 1"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)$(_count .partial)$(_count .index.json)" = 000 ]
}

@test "an append at the last operation on the original path survives" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
original = os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl")
def race(operation):
    def append(path, *args):
        if path == original:
            with open(path, "a") as writer:
                writer.write("last line\n")
        return operation(path, *args)
    return append
os.unlink = race(os.unlink)
os.rename = race(os.rename)
PY
  [ "$status" -eq 1 ]
  grep -qx 'last line' "$PROJECT/alpha.jsonl"
}

@test "a writer holding the staged chat forces restoration on manual apply" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
rename = os.rename
writers = []
def hold(source, target):
    writers.append(open(source, "a"))
    rename(source, target)
os.rename = hold
module.open_files = lambda: {(s.st_dev, s.st_ino) for s in map(lambda f: os.fstat(f.fileno()), writers)}
PY
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "a recreated chat cannot overwrite a staged original or be overwritten" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
rename = os.rename
def recreate(source, target):
    rename(source, target)
    with open(source, "x") as writer:
        writer.write("new version\n")
os.rename = recreate
PY
  [ "$status" -eq 1 ]
  grep -qx 'new version' "$PROJECT/alpha.jsonl"
  grep -qx 'private words of alpha' "$PROJECT"/.agent-history-stage-*/alpha.jsonl
}

@test "a handle opened during staged readback prevents removal" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
read = module.read_exactly
held = set()
def hold_after_read(stream, size):
    result = read(stream, size)
    if isinstance(stream.name, str) and stream.name.endswith(".jsonl"):
        info = os.fstat(stream.fileno())
        held.add((info.st_dev, info.st_ino))
    return result
module.read_exactly = hold_after_read
module.open_files = lambda: held.copy()
PY
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "a session that changes after its pack is in place stays" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
sync = module.sync_folder

def sync_then_append(path):
    sync(path)
    session = os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl")
    # Only the sync after the pack is in place, not the one that made the folder.
    if path == os.environ["AGENT_HISTORY_ARCHIVE_DIR"]:
        with open(session, "a") as handle:
            handle.write("late line\n")

module.sync_folder = sync_then_append
PY
  [ "$status" -eq 1 ]
  grep -q "late line" "$PROJECT/alpha.jsonl"
}

@test "the pack folder is synced between the new names and the removal" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
events = []
link, unlink, sync = os.link, os.unlink, module.sync_folder
os.link = lambda source, target: (events.append("link"), link(source, target))
os.unlink = lambda path: (path.endswith(".jsonl") and events.append("unlink " + os.path.basename(path)), unlink(path))
module.sync_folder = lambda path: (events.append("sync " + os.path.basename(path)), sync(path))
atexit.register(lambda: print("order:", ", ".join(events[events.index("link"):])))
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"order: link, link, sync archive, unlink alpha.jsonl"* ]]
}

@test "pack, index and folder get a full flush before the first removal" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
events = []
unlink, full = os.unlink, module.full_sync
module.full_sync = lambda handle: (events.append("flush"), full(handle))
os.unlink = lambda path: (path.endswith(".jsonl") and events.append("remove"), unlink(path))
# Folders made on the way are flushed too; count from the pack on.
compress = module.compress
module.compress = lambda files, output: (events.append("pack"), compress(files, output))[1]
atexit.register(lambda: print("order:", " ".join(events[events.index("pack"):])))
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"order: pack flush flush flush remove"* ]]
}

@test "the full flush is F_FULLFSYNC where it exists, and fsync where it fails" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
calls = []

def refuse(handle, command):
    calls.append(command)
    raise OSError(errno.ENOTSUP, "not here")

module.fcntl = types.SimpleNamespace(F_FULLFSYNC=51, fcntl=refuse, flock=module.fcntl.flock,
                                     LOCK_EX=module.fcntl.LOCK_EX, LOCK_NB=module.fcntl.LOCK_NB)
fsync = os.fsync
os.fsync = lambda handle: (calls.append("fsync"), fsync(handle))
atexit.register(lambda: print("calls:", calls[-2:]))
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"calls: [51, 'fsync']"* ]]
}

@test "a second run waits its turn, and a partial file of a killed run goes" {
  _session alpha
  _index alpha
  mkdir -p "$PACKS"
  : > "$PACKS/left.partial"
  run /usr/bin/python3 -c 'import fcntl, subprocess, sys
with open(sys.argv[1], "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    sys.exit(subprocess.run(sys.argv[2:]).returncode)' "$PACKS/.lock" "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"another run is moving files"* ]]
  [ -f "$PROJECT/alpha.jsonl" ] && [ -f "$PACKS/left.partial" ]
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$PACKS/left.partial" ]
}

@test "packs and their folder are for this user only" {
  _session alpha
  _index alpha
  umask 022
  "$SCRIPT" --apply
  run /usr/bin/python3 -c 'import os, sys
print(*sorted({oct(os.stat(os.path.join(sys.argv[1], name)).st_mode & 0o777) for name in os.listdir(sys.argv[1])
              if name != ".lock"}), oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$PACKS"
  [ "$output" = "0o600 0o700" ]
}

@test "a zstd that fails during --apply keeps the original" {
  _session alpha
  _index alpha
  AGENT_HISTORY_ZSTD=false run "$SCRIPT" --apply
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)$(_count .partial)" = 00 ]
}

@test "a transcript that grows while it is read stays" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
feed = module.feed

def feed_then_grow(pipe, block):
    feed(pipe, block)
    with open(os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl"), "a") as handle:
        handle.write("late line\n")
    module.feed = feed

module.feed = feed_then_grow
PY
  [ "$status" -eq 1 ]
  grep -q "late line" "$PROJECT/alpha.jsonl"
}

@test "a run killed after the index is written loses nothing" {
  _session alpha
  _index alpha
  cp -p "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
  _apply_patched <<'PY'
unlink = os.unlink

def killed(path):
    if path.endswith(".jsonl"):
        os._exit(9)
    unlink(path)

os.unlink = killed
PY
  [ "$status" -eq 9 ]
  cmp "$PROJECT"/.agent-history-stage-*/alpha.jsonl "$TEST_DIR/original"
  "$SCRIPT" --apply
  cmp "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
  "$SCRIPT" --restore alpha
  cmp "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
}

@test "interrupted recovery preserves a reopened chat and restores other staged chats" {
  _session alpha
  _session beta
  _index alpha beta
  _apply_patched <<'PY'
calls = 0
def interrupted():
    global calls
    calls += 1
    if calls == 2:
        os._exit(9)
    return set()
module.open_files = interrupted
PY
  [ "$status" -eq 9 ]
  printf 'reopened\n' > "$PROJECT/alpha.jsonl"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"staged conflicts: 1"* ]]
  [[ "$output" != *alpha* && "$output" != *secret-project* ]]
  grep -qx reopened "$PROJECT/alpha.jsonl"
  grep -qx 'private words of alpha' "$PROJECT"/.agent-history-conflict-*/alpha.jsonl
  grep -qx 'private words of beta' "$PROJECT/beta.jsonl"
}

@test "a relative archive folder works" {
  _session alpha
  _index alpha
  cd "$TEST_DIR"
  AGENT_HISTORY_ARCHIVE_DIR=relative/packs run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ -d "$TEST_DIR/relative/packs" ]
  [ ! -e "$PROJECT/alpha.jsonl" ]
}

@test "a rewrite that keeps the size and the mtime stays" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
sync = module.sync_folder

def sync_then_rewrite(path):
    sync(path)
    if path == os.environ["AGENT_HISTORY_ARCHIVE_DIR"]:
        session = os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl")
        info = os.stat(session)
        with open(session, "r+") as handle:
            handle.write("PRIVATE")
        os.utime(session, ns=(info.st_atime_ns, info.st_mtime_ns))

module.sync_folder = sync_then_rewrite
PY
  [ "$status" -eq 1 ]
  grep -q PRIVATE "$PROJECT/alpha.jsonl"
}

@test "a file rewritten during the read is not indexed" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
feed = module.feed

def feed_then_rewrite(pipe, block):
    feed(pipe, block)
    with open(os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl"), "r+") as handle:
        handle.write("PRIVATE")

module.feed = feed_then_rewrite
PY
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  run "$SCRIPT" --restore alpha
  [[ "$output" == *"no packed session with that id"* ]]
}

@test "a flush that fails with a disk error keeps the original" {
  _session alpha
  _index alpha
  mkdir -p "$PACKS"
  _apply_patched <<'PY'
def fail(handle, command):
    raise OSError(errno.EIO, "disk error")

module.fcntl = types.SimpleNamespace(F_FULLFSYNC=51, fcntl=fail, flock=module.fcntl.flock,
                                     LOCK_EX=module.fcntl.LOCK_EX, LOCK_NB=module.fcntl.LOCK_NB)
PY
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)" -eq 0 ]
}

@test "a pack without its index is an error, not a silent old copy" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  "$SCRIPT" --restore alpha
  echo more >> "$PROJECT/alpha.jsonl"
  _pack_again alpha 202001020000
  local indexes=("$PACKS"/*.index.json)
  rm "${indexes[1]}"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 1 ]
  [[ "$output" == *"can be old"* ]]
}

@test "the later pack is the newest, even with an older file time" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  echo "restored from a backup" > "$PROJECT/alpha.jsonl"
  _pack_again alpha 201901010000
  "$SCRIPT" --restore alpha
  [ "$(cat "$PROJECT/alpha.jsonl")" = "restored from a backup" ]
}

@test "an edited older copy is left alone and does not fail the restore" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  echo "late line" > "$PROJECT/alpha.jsonl"
  _pack_again alpha 202001020000
  "$SCRIPT" --restore alpha
  local older=("$PROJECT"/alpha.jsonl.older-*)
  echo edited > "${older[0]}"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  [[ "$output" == *"exist with other content"* ]]
  [[ "$output" == *"packed older copy was not restored"* ]]
  [[ "$output" != *"still holds"* ]]
  [ "$(cat "${older[0]}")" = edited ]
}

@test "a damaged pack falls back to another with the same content" {
  _session alpha
  _index alpha
  cp -p "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
  "$SCRIPT" --apply
  cp -p "$TEST_DIR/original" "$PROJECT/alpha.jsonl"
  "$SCRIPT" --apply
  local packs=("$PACKS"/*.zst)
  echo broken > "${packs[1]}"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  cmp "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
}

@test "a linked project folder skips only its own files" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  PROJECT="$CLAUDE_PROJECTS_DIR/-other"
  _session beta
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index beta
  "$SCRIPT" --apply
  mv "$PROJECT" "$TEST_DIR/moved"
  ln -s "$TEST_DIR/moved" "$PROJECT"
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  run "$SCRIPT" --restore beta
  [ "$status" -eq 1 ]
  [[ "$output" == *"a link leads out"* ]]
  [ ! -e "$TEST_DIR/moved/beta.jsonl" ]
}

@test "a pack name that is taken keeps the old pack and the original" {
  _session alpha
  _index alpha
  mkdir -p "$PACKS"
  echo old > "$PACKS/1-1.zst"
  _apply_patched <<'PY'
module.time.time_ns = lambda: 1
os.getpid = lambda: 1
PY
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(cat "$PACKS/1-1.zst")" = old ]
}

@test "apply clears a pack that a killed run did not finish, and no other" {
  _session alpha
  _index alpha
  mkdir -p "$PACKS"
  _apply_patched <<'PY'
link = os.link

def killed_before_the_index(source, target):
    if target.endswith(".index.json"):
        os._exit(9)
    link(source, target)

os.link = killed_before_the_index
PY
  [ "$status" -eq 9 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)$(_count .index.json)" = 10 ]
  # A finished pack that lost its index stays, with one link or with an
  # outside one. A folder with a pack name does not stop the run.
  echo kept > "$PACKS/1-1.zst"
  echo linked > "$PACKS/2-2.zst"
  ln "$PACKS/2-2.zst" "$TEST_DIR/outside"
  mkdir "$PACKS/3-3.zst"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ "$(cat "$PACKS/1-1.zst")" = kept ]
  [ "$(cat "$PACKS/2-2.zst")" = linked ]
  [ -d "$PACKS/3-3.zst" ]
  [ "$(_count .zst)$(_count .index.json)$(_count .partial)" = 410 ]
}

@test "ctrl-c before the index is linked leaves no pack" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
link = os.link

def stopped_before_the_index(source, target):
    if target.endswith(".index.json"):
        raise KeyboardInterrupt
    link(source, target)

os.link = stopped_before_the_index
PY
  [ "$status" -ne 0 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)$(_count .index.json)$(_count .partial)" = 000 ]
}

@test "without zstd nothing changes" {
  _session alpha
  _index alpha
  AGENT_HISTORY_ZSTD=no-such-zstd run "$SCRIPT" --apply
  [ "$status" -eq 3 ]
  [[ "$output" == *"brew install zstd"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "without an agentsview index nothing moves" {
  _session alpha
  run "$SCRIPT" --apply
  [ "$status" -eq 2 ]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "an age under 7 days is refused and moves nothing" {
  _session alpha
  _index alpha
  run "$SCRIPT" --days 1 --apply
  [ "$status" -eq 2 ]
  [[ "$output" == *"7 or more"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
}

_weekly_fixture() {
  export STATE="$HOME/.local/state/revamp"
  # Only a stub under this HOME may act as agentbrew.
  unset AGENTBREW_DIR DOTFILES_REPOS_DIR
  mkdir -p "$STATE"
  touch "$STATE/owner-time.lock"
  local now
  now="$(date +%s)"
  printf '{"prompts_through":%s,"app_through":%s}\n' "$now" "$now" > "$STATE/owner-time-meta.json"
  _session alpha
  _index alpha
  mkdir -p "$TEST_DIR/bin"
  export PATH="$TEST_DIR/bin:$PATH" AGENT_HISTORY_WEEKLY=1 AGENT_HISTORY_SNAPSHOT_WAIT=0
  cat > "$TEST_DIR/bin/agentsview" <<'SH'
#!/bin/sh
[ "$*" = "serve status" ] && [ "${STOPPED:-0}" = 0 ] || exit 1
echo "agentsview running"
SH
  cat > "$TEST_DIR/bin/lsof" <<'SH'
#!/bin/sh
printf 'p123\0\nf3\0D0x1\0i1\0\n'
[ "${LSOF_FAIL:-0}" = 0 ] || exit 1
if [ -n "${OPEN_CHAT:-}" ]; then
  python3 -c 'import os, sys
s = os.stat(os.environ["OPEN_CHAT"])
sys.stdout.buffer.write(f"f4\0D{s.st_dev:#x}\0i{s.st_ino}\0\n".encode())'
fi
SH
  chmod +x "$TEST_DIR/bin/"*
}

_weekly_run() {
  run python3 - "$SCRIPT" <<'PY'
import os, sqlite3, subprocess, sys, time
from pathlib import Path
if os.environ.get("SNAPSHOT_BUSY"):
    import fcntl
    lock = open(Path(os.environ["STATE"]) / "owner-time.lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
script = Path(sys.argv[1]).resolve()
db = Path(os.environ["AGENTSVIEW_DATA_DIR"]) / "sessions.db"
if db.exists():
    viewer = sqlite3.connect(db)
    viewer.execute("select count(*) from sessions").fetchone()
wrapper = script.parents[1] / "launchagents/bin/dotfiles-agent-history"
result = subprocess.run([wrapper, script, "--days", "7", "--apply"], capture_output=True)
assert not result.stderr
assert b'alpha' not in result.stdout and b'secret-project' not in result.stdout
sys.stdout.buffer.write(result.stdout)
sys.exit(result.returncode)
PY
}

@test "manual apply skips an open chat before writing a pack" {
  _weekly_fixture
  unset AGENT_HISTORY_WEEKLY
  export OPEN_CHAT="$PROJECT/alpha.jsonl"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ -f "$OPEN_CHAT" ]
  [ "$(_count .zst)" = 0 ]
}

@test "weekly job waits for a complete snapshot this week even after wake" {
  _weekly_fixture
  export SNAPSHOT_BUSY=1
  _weekly_run
  [ "$status" -eq 2 ]
  [[ "$output" == *"snapshot"* ]]
  unset SNAPSHOT_BUSY
  for meta in '{"prompts_through":1,"app_through":1}' '{}' invalid; do
    echo "$meta" > "$STATE/owner-time-meta.json"
    _weekly_run
    [ "$status" -eq 2 ]
    [[ "$output" == *"snapshot"* ]]
  done
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "only the prompts time must fall in the owner's current Sunday week" {
  _weekly_fixture
  TZ=UTC AGENT_HISTORY_OWNER_TZ=Asia/Tokyo python3 - "$SCRIPT" <<'PY'
import datetime, json, os, pathlib, runpy, sys, time
ready = runpy.run_path(sys.argv[1])["snapshot_ready"]
now = datetime.datetime(2026, 12, 27, 6, tzinfo=datetime.timezone.utc).timestamp()
time.time = lambda: now
state = pathlib.Path(os.environ["STATE"])
meta = state / "owner-time-meta.json"
# Saturday 15:00 UTC is Sunday midnight in the owner's zone.
start = now - 15 * 3600
for prompts in (start-1, now+1):
    meta.write_text(json.dumps(dict(prompts_through=prompts, app_through=start+300)))
    assert ready() is None, prompts
# The app usage mark says nothing about the chats: old, or never set.
for saved in (dict(prompts_through=start, app_through=1), dict(prompts_through=start+300)):
    meta.write_text(json.dumps(saved))
    with ready():
        pass
os.environ["AGENT_HISTORY_OWNER_TZ"] = "Unknown/Zone"
assert ready() is None
PY
}

@test "Tokyo retries on Monday after Toronto Sunday and skips the next nightly snapshot" {
  _weekly_fixture
  AGENT_HISTORY_OWNER_TZ=America/Toronto python3 - "$SCRIPT" "$PACKS" <<'PY'
import datetime, json, os, pathlib, runpy, sys, time
from zoneinfo import ZoneInfo
ready = runpy.run_path(sys.argv[1])["snapshot_ready"]
class Tokyo(ZoneInfo):
    @classmethod
    def from_file(cls, stream):
        return ZoneInfo("Asia/Tokyo")
ready.__globals__["ZoneInfo"] = Tokyo
def at(day, hour, minute, zone):
    return datetime.datetime(2026, 12, day, hour, minute, tzinfo=ZoneInfo(zone)).timestamp()
def daily(day, snapshot_day):
    time.time = lambda: at(day, 4, 30, "Asia/Tokyo")
    stamp = at(snapshot_day, 0, 5, "America/Toronto")
    meta = pathlib.Path(os.environ["STATE"]) / "owner-time-meta.json"
    meta.write_text(json.dumps(dict(prompts_through=stamp, app_through=stamp)))
    return ready()
assert daily(27, 26) is None
archive = pathlib.Path(sys.argv[2])
archive.mkdir()
with daily(28, 27) as proof:
    marker = archive / ".last-weekly-success"
    marker.touch()
    os.utime(marker, (time.time(), time.time()))
    assert ready.__globals__["packed_this_week"](archive, proof.week_start)
with daily(29, 28) as proof:
    assert ready.__globals__["packed_this_week"](archive, proof.week_start)
PY
}

@test "weekly job defers without snapshot metadata or the real lock" {
  _weekly_fixture
  mv "$STATE/owner-time.lock" "$STATE/other"
  ln -s other "$STATE/owner-time.lock"
  _weekly_run
  [ "$status" -eq 2 ]
  rm "$STATE/owner-time.lock"
  mv "$STATE/other" "$STATE/owner-time.lock"
  rm "$STATE/owner-time-meta.json"
  _weekly_run
  [ "$status" -eq 2 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly success rejects a linked marker without touching its target" {
  _weekly_fixture
  mkdir "$PACKS"
  touch -t 202001010000 "$TEST_DIR/target" "$TEST_DIR/reference"
  ln -s "$TEST_DIR/target" "$PACKS/.last-weekly-success"
  _weekly_run
  [ "$status" -eq 1 ]
  [ ! "$TEST_DIR/target" -nt "$TEST_DIR/reference" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  touch "$TEST_DIR/target"
  run "$SCRIPT" --check-weekly
  [ "$status" -eq 1 ]
  rm "$TEST_DIR/target"
  _weekly_run
  [ "$status" -eq 1 ]
  [ ! -e "$TEST_DIR/target" ]
  [ -f "$PROJECT/alpha.jsonl" ]
}

_recover_twice() {
  _weekly_fixture
  local stage="$PROJECT/.agent-history-stage-test"
  mkdir -m 700 "$stage"
  printf 'reopened\n' > "$PROJECT/live.jsonl"
  if [ "$1" = link ]; then
    ln "$PROJECT/live.jsonl" "$stage/live.jsonl"
  else
    printf 'previous\n' > "$stage/live.jsonl"
  fi
  _weekly_run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$PROJECT/alpha.jsonl" ]
  [ ! -e "$stage" ]
  if [ "$1" = link ]; then
    [[ "$output" != *conflicts* ]]
    [ "$(find "$PROJECT/live.jsonl" -links 1 | wc -l)" -eq 1 ]
  else
    [[ "$output" == *"staged conflicts: 1"* ]]
  fi
  touch -t 202001010000 "$PACKS/.last-weekly-success"
  _session alpha
  _weekly_run
  [ "$status" -eq 0 ]
  [[ "$output" != *conflicts* ]]
  [ "$(_count .zst)" = 2 ]
  grep -qx reopened "$PROJECT/live.jsonl"
  if [ "$1" != link ]; then
    grep -qx previous "$PROJECT"/.agent-history-conflict-*/live.jsonl
  fi
}

@test "a reopened chat leaves both copies and permits two weekly packs" {
  _recover_twice conflict
}

@test "two names after interrupted restoration permit two weekly packs" {
  _recover_twice link
}

_blocked_project() {
  _apply_patched "$@" <<'PY'
import sqlite3
viewer = sqlite3.connect(os.path.join(os.environ["AGENTSVIEW_DATA_DIR"], "sessions.db"))
viewer.execute("select count(*) from sessions").fetchone()
scan = os.scandir
def deny(path):
    if path == os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "gone"):
        os.rmdir(path)
    if os.path.basename(path) in ("-secret-project", "denied"):
        raise PermissionError(errno.EACCES, "denied", path)
    return scan(path)
os.scandir = deny
PY
}

@test "a partial scan recovers staging and packs readable chats, then retries the rest" {
  _weekly_fixture
  local stage="$CLAUDE_PROJECTS_DIR/readable/.agent-history-stage-test"
  mkdir -p "$CLAUDE_PROJECTS_DIR/readable"
  mkdir -m 700 "$stage"
  printf 'staged\n' > "$stage/recovered.jsonl"
  _session ../readable/beta
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index alpha ../readable/beta
  mkdir -p "$PACKS"
  printf 'existing\n' > "$PACKS/old.zst"
  _blocked_project
  [ "$status" -eq 1 ]
  [[ "$output" == *"history scan incomplete"* && "$output" != *secret-project* ]]
  [[ "$output" == *"chats"*'1 folder'*'PermissionError'*'check access rights'*'next run tries again'* ]]
  grep -qx staged "$CLAUDE_PROJECTS_DIR/readable/recovered.jsonl"
  [ ! -e "$stage" ]
  [ ! -e "$CLAUDE_PROJECTS_DIR/readable/beta.jsonl" ]
  [ ! -e "$PACKS/.last-weekly-success" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  grep -qx existing "$PACKS/old.zst"
  [ "$(_count .zst)" = 2 ]
  _weekly_run
  [ "$status" -eq 0 ]
  [ -f "$PACKS/.last-weekly-success" ]
  [ "$(_count .zst)" = 3 ]
  [ "$(_count .index.json)" = 2 ]
  [ ! -e "$PROJECT/alpha.jsonl" ]
}

@test "a dry run warns about incomplete totals and still reports them" {
  _weekly_fixture
  unset AGENT_HISTORY_WEEKLY
  mkdir -p "$AGENTSVIEW_DATA_DIR/denied" "$PACKS/denied" "$CLAUDE_PROJECTS_DIR/denied"
  _blocked_project --days=7
  [ "$status" -eq 0 ]
  [[ "$output" == *"history scan incomplete"* && "$output" == *"total:"* ]]
  [[ "$output" == *"chats"*"2 folders"*"viewer data"*"1 folder"*"packs"*"1 folder"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "missing projects and viewer folders report exactly like empty folders" {
  _index
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  local with_index="$output"
  rmdir "$PROJECT" "$CLAUDE_PROJECTS_DIR"
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [ "$output" = "$with_index" ]
  mv "$AGENTSVIEW_DATA_DIR" "$TEST_DIR/saved"
  mkdir "$AGENTSVIEW_DATA_DIR"
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  local without_index="$output"
  [[ "$output" != *"history scan incomplete"* ]]
  rmdir "$AGENTSVIEW_DATA_DIR"
  run "$SCRIPT"
  [ "$status" -eq 2 ]
  [ "$output" = "$without_index" ]
}

@test "a folder gone during the walk does not block weekly success" {
  _weekly_fixture
  mv "$PROJECT" "$TEST_DIR/aside"
  mkdir "$CLAUDE_PROJECTS_DIR/gone"
  _blocked_project
  [ "$status" -eq 0 ]
  [[ "$output" != *"history scan incomplete"* ]]
  [ ! -e "$CLAUDE_PROJECTS_DIR/gone" ]
  [ -f "$PACKS/.last-weekly-success" ]
}

@test "a file gone between listing and lstat does not block weekly success" {
  _weekly_fixture
  _session gone
  _apply_patched <<'PY'
import sqlite3
viewer = sqlite3.connect(os.path.join(os.environ["AGENTSVIEW_DATA_DIR"], "sessions.db"))
viewer.execute("select count(*) from sessions").fetchone()
look = os.lstat
def vanish(path, *args, **kwargs):
    if path.endswith("/gone.jsonl"):
        os.unlink(path)
    return look(path, *args, **kwargs)
os.lstat = vanish
PY
  [ "$status" -eq 0 ]
  [[ "$output" != *"history scan incomplete"* ]]
  [ ! -e "$PROJECT/gone.jsonl" ]
  [ -f "$PACKS/.last-weekly-success" ]
  [ "$(_count .zst)" = 1 ]
}

@test "a hard-linked chat alone completes the week without any packs" {
  _weekly_fixture
  ln "$PROJECT/alpha.jsonl" "$TEST_DIR/other"
  _weekly_run
  [ "$status" -eq 0 ]
  [ "$(grep -c 'skipped: 1 (multiple hard links)' <<< "$output")" = 1 ]
  [ -f "$PACKS/.last-weekly-success" ]
  [ "$(_count .zst)" = 0 ]
  for _ in 1 2 3; do
    _weekly_run
    [ "$status" -eq 0 ]
    [[ "$output" == *"already packed this week"* ]]
    [ "$(_count .zst)" = 0 ]
  done
  [ "$PROJECT/alpha.jsonl" -ef "$TEST_DIR/other" ]
}

@test "the weekly pack contains only the eligible single-link chat" {
  _weekly_fixture
  _session beta
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index alpha beta
  ln "$PROJECT/alpha.jsonl" "$TEST_DIR/other"
  cp "$PROJECT/beta.jsonl" "$TEST_DIR/expected"
  _weekly_run
  [ "$status" -eq 0 ]
  [[ "$output" == *"skipped: 1 (multiple hard links)"* ]]
  [ "$PROJECT/alpha.jsonl" -ef "$TEST_DIR/other" ]
  [ ! -e "$PROJECT/beta.jsonl" ]
  [ -f "$PACKS/.last-weekly-success" ]
  [ "$(_count .zst)" = 1 ]
  zstd -dc "$PACKS"/*.zst | cmp - "$TEST_DIR/expected"
}

@test "weekly job packs once and a second pass creates no new pack" {
  _weekly_fixture
  _weekly_run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)" = 1 ]
  [ -f "$PACKS/.last-weekly-success" ]
  _session alpha
  _weekly_run
  [ "$status" -eq 0 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)" = 1 ]
  [[ "$output" == *"moved: 0"* ]]
}

@test "weekly job leaves stopped and missing indexes alone with status 2" {
  _weekly_fixture
  export STOPPED=1
  _weekly_run
  [ "$status" -eq 2 ]
  [ ! -e "$PACKS" ]
  unset STOPPED
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _weekly_run
  [ "$status" -eq 2 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
  [ ! -e "$AGENTSVIEW_DATA_DIR/sessions.db" ]
}

@test "weekly job skips a chat held open by another program" {
  _weekly_fixture
  export OPEN_CHAT="$PROJECT/alpha.jsonl"
  _weekly_run
  [ "$status" -eq 0 ]
  [ -f "$OPEN_CHAT" ]
  [ "$(_count .zst)" = 0 ]
}

@test "weekly scheduling is off for zero and ages below seven" {
  launchagent_preference_off() { return 1; }
  eval "$(sed -n '/^should_skip_agent() {/,/^}/p' "$BATS_TEST_DIRNAME/../.chezmoiscripts/run_onchange_launchagents.sh.tmpl")"
  AGENT_HISTORY_DAYS=0 should_skip_agent agent-history
  AGENT_HISTORY_DAYS=6 should_skip_agent agent-history
  AGENT_HISTORY_DAYS=7
  run should_skip_agent agent-history
  [ "$status" -eq 1 ]
}

@test "weekly job cannot remove chats when the open file list fails" {
  _weekly_fixture
  export LSOF_FAIL=1
  _weekly_run
  [ "$status" -eq 1 ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly health warns only after two missed Sunday slots" {
  python3 - "$SCRIPT" "$PACKS" <<'PY'
import datetime as dt, os, pathlib, runpy, sys
module = runpy.run_path(sys.argv[1])
current = module["weekly_current"]
archive = pathlib.Path(sys.argv[2])
plist = pathlib.Path.home() / "Library/LaunchAgents/com.dotfiles.agent-history.plist"
plist.parent.mkdir(parents=True)
plist.touch()
installed = dt.datetime(2026, 12, 12, 10).timestamp()
os.utime(plist, (installed, installed))
assert current(archive, dt.datetime(2026, 12, 20, 4, 29))
assert not current(archive, dt.datetime(2026, 12, 20, 4, 31))
archive.mkdir()
stamp = archive / ".last-weekly-success"
stamp.touch()
success = dt.datetime(2026, 12, 20, 4, 32).timestamp()
os.utime(stamp, (success, success))
assert current(archive, dt.datetime(2026, 12, 27, 5))
assert not current(archive, dt.datetime(2027, 1, 3, 5))
PY
}

# _owner_time <folder> [exit status] — a synthetic `owner-time` under launchd:
# it cannot read the app data, so only `snapshot --prompts` can save. It records
# each call, and saves current prompts or fails and saves nothing.
# OWNER_TIME_OLD=1 is an owner-time from before --prompts.
_owner_time() {
  export CALLS="$TEST_DIR/owner-time.calls" OWNER_TIME_STATUS="${2:-0}"
  mkdir -p "$1"
  cat > "$1/owner-time" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$CALLS"
if [ "${OWNER_TIME_OLD:-0}" = 1 ] && [ "$*" != snapshot ]; then
  echo "usage: owner-time snapshot | owner-time weeks --json" >&2
  exit 64
fi
if [ "$*" != "snapshot --prompts" ]; then
  echo "owner-time: cannot read the app usage database (needs Full Disk Access)" >&2
  exit 2
fi
if [ "$OWNER_TIME_STATUS" != 0 ]; then
  echo "owner-time: could not read 1 transcript files or folders" >&2
  echo "owner-time: /synthetic/private/path" >&2
  exit "$OWNER_TIME_STATUS"
fi
[ "${NO_PROOF:-0}" = 0 ] || exit 0
# The real command creates its lock before it saves.
touch "$STATE/owner-time.lock"
now=$(date +%s)
printf '{"prompts_through":%s,"app_through":1}\n' "$now" > "$STATE/owner-time-meta.json"
SH
  chmod +x "$1/owner-time"
}

_old_snapshot() {
  echo '{"prompts_through":1,"app_through":1}' > "$STATE/owner-time-meta.json"
}

@test "weekly job makes an old snapshot itself and then packs" {
  _weekly_fixture
  _owner_time "$HOME/apps/tooling/agentbrew/revamp/bin"
  _old_snapshot
  _weekly_run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$CALLS")" = "snapshot --prompts" ]
  [ ! -e "$PROJECT/alpha.jsonl" ]
  [ "$(_count .zst)" = 1 ]
}

@test "weekly job makes a missing snapshot with the installed owner-time" {
  _weekly_fixture
  _owner_time "$TEST_DIR/bin"
  rm "$STATE/owner-time-meta.json" "$STATE/owner-time.lock"
  _weekly_run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$(cat "$CALLS")" = "snapshot --prompts" ]
  [ "$(_count .zst)" = 1 ]
}

@test "weekly job keeps a current prompt snapshot whatever the app mark says" {
  _weekly_fixture
  _owner_time "$HOME/apps/tooling/agentbrew/revamp/bin"
  printf '{"prompts_through":%s,"app_through":1}\n' "$(date +%s)" > "$STATE/owner-time-meta.json"
  _weekly_run
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ ! -e "$CALLS" ]
  [ "$(_count .zst)" = 1 ]
}

@test "weekly job packs nothing after a failed snapshot and says why in one line" {
  _weekly_fixture
  _owner_time "$HOME/apps/tooling/agentbrew/revamp/bin" 2
  _old_snapshot
  _weekly_run
  [ "$status" -eq 2 ]
  [ "$output" = "  skipped: 1 (weekly snapshot unavailable: owner-time snapshot exit 2: transcript files or folders)" ]
  [ "$(cat "$CALLS")" = "snapshot --prompts" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly job asks for an agentbrew update when owner-time does not know --prompts" {
  _weekly_fixture
  _owner_time "$HOME/apps/tooling/agentbrew/revamp/bin"
  _old_snapshot
  export OWNER_TIME_OLD=1
  _weekly_run
  [ "$status" -eq 2 ]
  [ "$output" = "  skipped: 1 (weekly snapshot unavailable: owner-time does not know snapshot --prompts; update agentbrew)" ]
  [ "$(cat "$CALLS")" = "snapshot --prompts" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly job starts no second snapshot while one is running" {
  _weekly_fixture
  _owner_time "$TEST_DIR/bin"
  _old_snapshot
  export SNAPSHOT_BUSY=1
  _weekly_run
  [ "$status" -eq 2 ]
  [ "$output" = "  skipped: 1 (weekly snapshot unavailable: another snapshot is still running)" ]
  [ ! -e "$CALLS" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly job waits for a running snapshot and then packs without its own" {
  _weekly_fixture
  _owner_time "$TEST_DIR/bin"
  _old_snapshot
  export AGENT_HISTORY_SNAPSHOT_WAIT=60
  # Holds the lock as a running snapshot does, then publishes and lets go.
  python3 - "$STATE" "$TEST_DIR/held" 3>&- <<'PY' &
import fcntl, json, pathlib, sys, time
state, held = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
with open(state / "owner-time.lock", "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    held.touch()
    time.sleep(4)
    now = time.time()
    (state / "owner-time-meta.json").write_text(json.dumps(dict(prompts_through=now, app_through=1)))
PY
  while [ ! -e "$TEST_DIR/held" ]; do sleep 0.1; done
  _weekly_run
  wait
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ "$output" == *"moved: 1 file(s)"* ]]
  [ ! -e "$CALLS" ]
}

@test "weekly job starts no snapshot while another run of the job decides" {
  _weekly_fixture
  _owner_time "$TEST_DIR/bin"
  _old_snapshot
  python3 - "$STATE/agent-history.lock" "$TEST_DIR/held" "$TEST_DIR/done" 3>&- <<'PY' &
import fcntl, os, pathlib, sys, time
with open(sys.argv[1], "a") as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    pathlib.Path(sys.argv[2]).touch()
    while not os.path.exists(sys.argv[3]):
        time.sleep(0.1)
PY
  while [ ! -e "$TEST_DIR/held" ]; do sleep 0.1; done
  _weekly_run
  touch "$TEST_DIR/done"
  wait
  [ "$status" -eq 2 ]
  [[ "$output" == *"another snapshot is still running"* ]]
  [ ! -e "$CALLS" ]
}

@test "a chat that opens and grows after its pack is written is never lost" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
retire = module.retire

def grown_before_removal(records):
    with open(records[0][0], "a") as chat:
        chat.write("later words\n")
    return retire(records)

module.retire = grown_before_removal
PY
  [ "$status" -eq 1 ]
  [ "$(_count .zst)" -eq 1 ]
  cp "$PROJECT/alpha.jsonl" "$TEST_DIR/grown"
  [ "$(wc -l < "$TEST_DIR/grown")" -eq 2 ]
  # The next run, while the index still has the old size: nothing goes.
  touch -t 202001010000 "$PROJECT/alpha.jsonl"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  cmp "$PROJECT/alpha.jsonl" "$TEST_DIR/grown"
  [ "$(_count .zst)" -eq 1 ]
  # The next run after the index caught up: the whole chat is packed.
  _pack_again alpha 202001010000
  [ ! -e "$PROJECT/alpha.jsonl" ]
  run "$SCRIPT" --restore alpha
  [ "$status" -eq 0 ]
  cmp "$PROJECT/alpha.jsonl" "$TEST_DIR/grown"
}

@test "weekly job names a missing owner-time and packs nothing" {
  _weekly_fixture
  _old_snapshot
  PATH="$TEST_DIR/bin:/usr/bin:/bin" _weekly_run
  [ "$status" -eq 2 ]
  [ "$output" = "  skipped: 1 (weekly snapshot unavailable: agentbrew owner-time not found)" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}

@test "weekly job packs nothing when the snapshot run saves no current proof" {
  _weekly_fixture
  _owner_time "$HOME/apps/tooling/agentbrew/revamp/bin"
  _old_snapshot
  export NO_PROOF=1
  _weekly_run
  [ "$status" -eq 2 ]
  [ "$output" = "  skipped: 1 (weekly snapshot unavailable: no current snapshot after owner-time)" ]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$PACKS" ]
}
