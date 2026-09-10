#!/bin/bash
# run-all.sh -- z language test matrix (tests/*.zig + tests-fail/ expect-reject group).
# Thin suite wrapper: same CLI as the engine ([-jN] [keyword...]); suite identity
# travels via ZIG_CO_SUITE_* ENV (see work/run.sh), keeping wrapper CLIs unambiguous.
# [slim V86] home-grown backends removed, always LLVM.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_START_LABEL="matrix"
export ZIG_CO_SUITE_SUMMARY_LABEL="summary"
export ZIG_CO_SUITE_DETAILS_TITLE="---- failure details ----"
export ZIG_CO_SUITE_LOG_LABEL="matrix"
export ZIG_CO_SUITE_EMPTY_MSG="no cases matched"
export ZIG_CO_SUITE_CASE_SPECS="tests:tests tests-fail:tests-fail"
export ZIG_CO_SUITE_TAXONOMY="trio"
export ZIG_CO_SUITE_NEG_KINDS="tests-fail"
export ZIG_CO_SUITE_BINPREFIX="t"
export ZIG_CO_SUITE_RUNDIR_PREFIX="zrun"
export ZIG_CO_SUITE_OUT_SUBDIR=""
export ZIG_CO_SUITE_LOGTAG="run-all-llvm"
export ZIG_CO_SUITE_LATEST="run-all-latest.log"
export ZIG_CO_SUITE_STALE_NOUN="results would falsely regress"
exec "$SCRIPT_DIR/run.sh" "$@"
