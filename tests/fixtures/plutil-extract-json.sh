#!/bin/bash
# Linux CI adapter for the two string extractions used by the standalone guard.
set -eu
[[ $# == 7 && $1 == -extract && $3 == raw && $4 == -o && $5 == - && $6 == -- && $7 == - ]]
case "$2" in
  tool_input.command|cwd) exec /usr/bin/jq -er --arg key "$2" 'getpath($key | split(".")) | strings' ;;
  *) exit 1 ;;
esac
