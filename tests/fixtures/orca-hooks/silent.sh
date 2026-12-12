#!/bin/sh
# A working Orca hook that answers nothing at all: an empty reply is no
# decision, so it fails open.
cat >/dev/null
exit 0
