#!/bin/bash
# run-probe.sh -- tests-probe/ probe matrix (triage stage only; cases must compile and
# run clean, anything else is triaged by verdict):
#   REJECT  graceful compile-time rejection - "over-strict guard" suspect: qualifying
#           probes should run clean; if semantics truly demand rejection, hand-triage to
#           tests-reject/ (with // error: notes)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - iron proof of a new bug, to
#           tests-bug/ with a booking note
#   RUNFAIL compile ok but run failed/timed out - runtime bug or probe bug
# Thin suite wrapper over work/run.sh ([-jN] [keyword...]).
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-probe"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
