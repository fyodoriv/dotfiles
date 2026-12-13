#!/bin/sh
# A broken Orca hook: it answers {} and exits 0, but leaves a background
# child that keeps stdout open. An agent that reads stdout through a pipe
# waits until that child closes it.
cat >/dev/null
sleep 20 2>/dev/null &
printf '{}\n'
exit 0
