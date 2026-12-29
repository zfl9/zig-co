#!/bin/bash
# run-bug.sh -- tests-bug/ booked-bug matrix (forward mode).
# Thin wrapper over work/run.sh [-jN] [keyword...]; any non-green verdict means the booking holds.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-bug"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
