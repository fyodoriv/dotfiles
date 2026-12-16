# Open the log before starting the job, as launchd does.
check_log_trim() {
  local log="$HOME/.local/share/dotfiles/logs/$1.log" marker="$2"
  shift 2
  mkdir -p "$(dirname "$log")"
  seq -f 'old line %g' 1 600 > "$log"
  "$@" >> "$log" 2>&1
  grep '^old line ' "$log" > "$TEST_DIR/retained"
  seq -f 'old line %g' 101 600 > "$TEST_DIR/expected"
  diff -u "$TEST_DIR/expected" "$TEST_DIR/retained"
  grep -Fq "$marker" "$log"
}
