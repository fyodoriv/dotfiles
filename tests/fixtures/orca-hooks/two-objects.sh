#!/bin/sh
# A broken Orca hook: two JSON objects are not "nothing or {}".
cat >/dev/null
printf '{}{}\n'
