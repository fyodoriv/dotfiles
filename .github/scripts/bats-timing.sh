#!/bin/bash
# Bats invokes this once with one input line per file, in suite order.
exec parallel --joblog "${BATS_JOBLOG:?}" "$@"
