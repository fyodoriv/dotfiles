#!/bin/bash
# Stay registered for one poll, then fail the first bootstrap with error 5.
echo "$1" >> "$HOME/calls"
case "$1" in
  bootout) touch "$HOME/unloading" ;;
  print)
    [ -e "$HOME/unloading" ] || exit 113
    if [ -n "${OLD_PLIST:-}" ] && ! grep -qx old "$OLD_PLIST"; then
      touch "$HOME/early-replacement"
    fi
    if [ -e "$HOME/polled" ]; then
      rm "$HOME/unloading"
      exit 113
    fi
    touch "$HOME/polled" ;;
  bootstrap)
    [ ! -e "$HOME/unloading" ] || exit 5
    if [ ! -e "$HOME/retried" ]; then
      touch "$HOME/retried"
      exit 5
    fi
    touch "$HOME/loaded" ;;
esac
