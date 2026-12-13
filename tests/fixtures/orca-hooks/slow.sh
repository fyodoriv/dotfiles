#!/bin/sh
# A slow but working Orca hook: it answers {} after 1 second.
cat >/dev/null
sleep 1
printf '{}\n'
