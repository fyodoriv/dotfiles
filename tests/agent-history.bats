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
  COPY="$AGENT_HISTORY_ARCHIVE_DIR/-secret-project"
  mkdir -p "$HOME" "$PROJECT" "$AGENTSVIEW_DATA_DIR"
}

teardown() { rm -rf "$TEST_DIR"; }

# _session <name> [touch stamp] — a synthetic transcript, old unless stamped.
_session() {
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
  run /usr/bin/python3 - "$SCRIPT" "$TEST_DIR/patch.py" <<'PY'
import atexit, gzip, importlib.machinery, os, sys, types
loader = importlib.machinery.SourceFileLoader("agent_history", sys.argv[1])
module = types.ModuleType(loader.name)
loader.exec_module(module)
exec(open(sys.argv[2]).read())
sys.argv = ["agent-history", "--apply"]
sys.exit(module.main())
PY
}

@test "the default is a dry run that changes nothing and names nothing" {
  _session alpha
  _index alpha
  run "$SCRIPT"
  [ "$status" -eq 0 ]
  [[ "$output" == *"dry run, nothing changes"* ]]
  [[ "$output" == *"rule (14 days) moves: 1 file(s)"* ]]
  [[ "$output" != *alpha* && "$output" != *secret-project* && "$output" != *"private words"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$AGENT_HISTORY_ARCHIVE_DIR" ]
}

@test "apply moves an old indexed transcript into an identical gzip copy" {
  _session alpha
  _index alpha
  cp -p "$PROJECT/alpha.jsonl" "$TEST_DIR/original"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [[ "$output" == *"moved: 1 file(s)"* ]]
  [ ! -e "$PROJECT/alpha.jsonl" ]
  gzip -dc "$COPY/alpha.jsonl.gz" | cmp - "$TEST_DIR/original"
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

@test "a restored session that grew keeps the earlier copy too" {
  _session alpha
  _index alpha
  "$SCRIPT" --apply
  gzip -dc "$COPY/alpha.jsonl.gz" > "$PROJECT/alpha.jsonl"
  echo more >> "$PROJECT/alpha.jsonl"
  touch -t 202001020000 "$PROJECT/alpha.jsonl"
  rm "$AGENTSVIEW_DATA_DIR/sessions.db"
  _index alpha
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ "$(find "$COPY" -name '*.gz' | wc -l | tr -d ' ')" -eq 2 ]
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

@test "a copy that cannot be written keeps the original" {
  _session alpha
  _index alpha
  mkdir -p "$AGENT_HISTORY_ARCHIVE_DIR"
  : > "$COPY"
  run "$SCRIPT" --apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed and kept: 1"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "a corrupt earlier copy keeps the original" {
  _session alpha
  _index alpha
  mkdir -p "$COPY"
  printf '\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\x03garbage!' > "$COPY/alpha.jsonl.gz"
  run "$SCRIPT" --apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed and kept: 1"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "a session that changes after its copy is in place stays" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
replace = os.replace

def replace_then_append(source, target):
    replace(source, target)
    with open(os.path.join(os.environ["CLAUDE_PROJECTS_DIR"], "-secret-project", "alpha.jsonl"), "a") as session:
        session.write("late line\n")

os.replace = replace_then_append
PY
  [ "$status" -eq 1 ]
  grep -q "late line" "$PROJECT/alpha.jsonl"
}

@test "a copy that lost a byte keeps the original" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
write = gzip.GzipFile.write
gzip.GzipFile.write = lambda self, data: write(self, data[:-1])
PY
  [ "$status" -eq 1 ]
  [[ "$output" == *"failed and kept: 1"* ]]
  [ -f "$PROJECT/alpha.jsonl" ]
  [ ! -e "$COPY/alpha.jsonl.gz" ]
}

@test "each run writes a partial file of its own" {
  _session alpha
  _index alpha
  mkdir -p "$COPY/alpha.jsonl.gz.partial"
  run "$SCRIPT" --apply
  [ "$status" -eq 0 ]
  [ ! -e "$PROJECT/alpha.jsonl" ]
  [ -f "$COPY/alpha.jsonl.gz" ]
}

@test "the copy folder is synced between the new name and the removal" {
  _session alpha
  _index alpha
  _apply_patched <<'PY'
events = []
replace, unlink, sync = os.replace, os.unlink, module.sync_folder
os.replace = lambda source, target: (events.append("replace"), replace(source, target))
os.unlink = lambda path: (events.append("unlink " + os.path.basename(path)), unlink(path))
module.sync_folder = lambda path: (events.append("sync " + os.path.basename(path)), sync(path))
atexit.register(lambda: print("order:", ", ".join(events[events.index("replace"):])))
PY
  [ "$status" -eq 0 ]
  [[ "$output" == *"order: replace, sync -secret-project, unlink alpha.jsonl"* ]]
}

@test "copies and their folders are for this user only" {
  _session alpha
  _index alpha
  umask 022
  "$SCRIPT" --apply
  run /usr/bin/python3 -c 'import os, sys
print(*[oct(os.stat(path).st_mode & 0o777) for path in sys.argv[1:]])' \
    "$AGENT_HISTORY_ARCHIVE_DIR" "$COPY" "$COPY/alpha.jsonl.gz"
  [ "$output" = "0o700 0o700 0o600" ]
  [ -z "$(find "$COPY" -name '*.partial')" ]
}

@test "the scheduled step does not fail without an agentsview index" {
  source "$BATS_TEST_DIRNAME/../bin/agent-scratch-prune"
  _session alpha
  AGENT_HISTORY_DAYS=14 prune_agent_history
  [ -f "$PROJECT/alpha.jsonl" ]
}

@test "the scheduled step is off unless agent_history_days is 7 or more" {
  source "$BATS_TEST_DIRNAME/../bin/agent-scratch-prune"
  _session alpha
  _index alpha
  AGENT_HISTORY_DAYS=0 prune_agent_history
  AGENT_HISTORY_DAYS=6 prune_agent_history
  unset AGENT_HISTORY_DAYS
  prune_agent_history
  [ -f "$PROJECT/alpha.jsonl" ]
  DRY_RUN=true AGENT_HISTORY_DAYS=14 prune_agent_history
  [ -f "$PROJECT/alpha.jsonl" ]
  DRY_RUN=false AGENT_HISTORY_DAYS=14 prune_agent_history
  [ ! -e "$PROJECT/alpha.jsonl" ]
}
