#!/bin/bash
# Print the one branch advertised as HEAD. A successful query with no
# unambiguous branch prints nothing. A failed query returns nonzero.
remote_default_branch() {
  local refs
  refs=$(git ls-remote --symref "$1" HEAD) || return 1
  awk '$1 == "ref:" && $2 ~ /^refs\/heads\// && $3 == "HEAD" {
         sub(/^refs\/heads\//, "", $2)
         branch = $2
         count++
       }
       END { if (count == 1 && branch != "HEAD") print branch }' <<< "$refs"
}
