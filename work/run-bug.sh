#!/bin/bash
# run-bug.sh -- tests-bug/ booked-bug matrix (same four-state verdicts as run-probe.sh).
# Thin suite wrapper: same CLI as the engine ([-jN] [keyword...]); suite identity
# travels via ZIG_CO_SUITE_* ENV (see work/run.sh), keeping wrapper CLIs unambiguous.
# Four verdict states (same semantics as run-probe.sh):
#   PASS    compile+run success (asserts inside files) - bug fixed, promotable to
#           tests/
#   REJECT  graceful compile-time rejection - still a bug if the bug expects pass
#           (over-strict guard)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - still booked
#   RUNFAIL compile ok but run failed/timed out - still booked
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_START_LABEL="booked-bug matrix"
export ZIG_CO_SUITE_SUMMARY_LABEL="booked-bug summary"
export ZIG_CO_SUITE_DETAILS_TITLE="---- non-PASS details ----"
export ZIG_CO_SUITE_LOG_LABEL="bug matrix"
export ZIG_CO_SUITE_EMPTY_MSG="no cases matched (tests-bug/ empty?)"
export ZIG_CO_SUITE_CASE_SPECS="bug:tests-bug"
export ZIG_CO_SUITE_TAXONOMY="quad"
export ZIG_CO_SUITE_NEG_KINDS=""
export ZIG_CO_SUITE_BINPREFIX="x"
export ZIG_CO_SUITE_RUNDIR_PREFIX="zb"
export ZIG_CO_SUITE_OUT_SUBDIR="bug"
export ZIG_CO_SUITE_LOGTAG="run-bug"
export ZIG_CO_SUITE_LATEST="run-bug-latest.log"
export ZIG_CO_SUITE_STALE_NOUN="bug verdicts untrusted"
exec "$SCRIPT_DIR/run.sh" "$@"
