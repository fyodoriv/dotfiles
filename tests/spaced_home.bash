# Run a command in a synthetic home. Its first word is a sibling path
# that tests can populate to detect accidental word splitting.
run_in_spaced_home() {
  local fixture="$1"
  shift
  mkdir -p "$fixture/shared accounts"
  run env HOME="$fixture/shared accounts" "$@"
}
