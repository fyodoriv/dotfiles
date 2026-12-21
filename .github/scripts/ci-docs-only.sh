#!/bin/bash
# Print "true" when a pull request changes only prose docs, else "false".
# Prose docs are docs/*.md (top level only) and README.md. The test job then
# skips its heavy steps but still runs the docs checks, so it still reports.
# Usage: ci-docs-only.sh <base-sha>
set -euo pipefail

base="${1:?usage: ci-docs-only.sh <base-sha>}"
merge_base="$(git merge-base HEAD "$base")"
files="$(git diff --name-only --no-renames "$merge_base" HEAD)"

if [ -z "$files" ]; then
  echo false
  exit 0
fi

while IFS= read -r file; do
  case "$file" in
    README.md | docs/*.md)
      [[ "$file" != docs/*/* ]] || { echo false; exit 0; } ;;
    *)
      echo false
      exit 0 ;;
  esac
done <<< "$files"
echo true
