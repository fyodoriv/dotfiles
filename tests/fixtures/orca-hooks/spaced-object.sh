#!/bin/sh
# A working Orca hook that answers an empty object with a space in it.
cat >/dev/null
printf '{ }\n'
