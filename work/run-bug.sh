#!/bin/bash
# run-bug.sh -- tests-bug/ booked-bug matrix (cases must compile and run clean; any
# other verdict means the booking still holds):
#   REJECT  graceful compile-time rejection - still a bug if the case expects pass
#           (over-strict guard)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - still booked
#   RUNFAIL compile ok but run failed/timed out - still booked
# Thin suite wrapper over work/run.sh ([-jN] [keyword...]).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-bug"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
