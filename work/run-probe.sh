#!/bin/bash
# run-probe.sh -- tests-probe/ probe matrix (triage stage only).
# Thin suite wrapper: same CLI as the engine ([-jN] [keyword...]); suite identity
# travels via ZIG_CO_SUITE_* ENV (see work/run.sh), keeping wrapper CLIs unambiguous.
# Four verdict states (probe staging only; REJECT/CRASH split beyond run-all):
#   PASS    compile+run success (asserts live inside probe files: wrong values mean
#           rc!=0)
#   REJECT  graceful compile-time rejection - "over-strict guard" suspect: qualifying
#           probes should run clean; if semantics truly demand rejection, hand-triage to
#           tests-fail/ (with // error: notes)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - iron proof of a new bug, to
#           tests-bug/ with a booking note
#   RUNFAIL compile ok but run failed/timed out - runtime bug or probe bug
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_START_LABEL="probe matrix"
export ZIG_CO_SUITE_SUMMARY_LABEL="probe summary"
export ZIG_CO_SUITE_DETAILS_TITLE="---- non-PASS details ----"
export ZIG_CO_SUITE_LOG_LABEL="probe"
export ZIG_CO_SUITE_EMPTY_MSG="no cases matched (tests-probe/ empty?)"
export ZIG_CO_SUITE_CASE_SPECS="probe:tests-probe"
export ZIG_CO_SUITE_TAXONOMY="quad"
export ZIG_CO_SUITE_NEG_KINDS=""
export ZIG_CO_SUITE_BINPREFIX="x"
export ZIG_CO_SUITE_RUNDIR_PREFIX="zprobe"
export ZIG_CO_SUITE_OUT_SUBDIR="probe"
export ZIG_CO_SUITE_LOGTAG="run-probe"
export ZIG_CO_SUITE_LATEST="run-probe-latest.log"
export ZIG_CO_SUITE_STALE_NOUN="probe results untrusted"
exec "$SCRIPT_DIR/run.sh" "$@"
