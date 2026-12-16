#!/bin/bash
# Use the runner's Ubuntu mirrors and signing keys, without extra vendor feeds.
set -euo pipefail
apt=(apt-get
  -o Dir::Etc::sourcelist=/etc/apt/sources.list.d/ubuntu.sources
  -o Dir::Etc::sourceparts=-
)
case "$1" in
  install)
    shift
    sudo "${apt[@]}" update --error-on=any
    sudo "${apt[@]}" install -y "$@"
    ;;
  download) exec "${apt[@]}" "$@" ;;
  *) exit 2 ;;
esac
