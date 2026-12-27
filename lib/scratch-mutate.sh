#!/bin/bash
# dotfiles: sourced-library
# Stop between operations. Killing a running rm or Git can leave a checkout
# with its metadata gone and its files still in the next scan.
_check_budget() {
  if (( SECONDS >= ${SCRATCH_LIMIT:-1200} )); then exit 124; fi
}

# The supervisor bounds all reads, including Git helpers in pipelines.
# Ask it to wait through this one mutation before doing any more checks.
scratch_mutate() {
  local reply status=0
  _check_budget
  printf 'B%010d' "$$" >&"$SCRATCH_CONTROL" || exit 1
  IFS= read -r -n 1 -u "$SCRATCH_CONTROL" reply || exit 1
  [ "$reply" = Y ] || exit 1
  "$@" || status=$?
  printf E >&"$SCRATCH_CONTROL" || exit 1
  return "$status"
}
