#!/bin/bash
# run-tests.sh -- tests/ acceptance matrix (cases must compile and run clean).
# Thin suite wrapper over work/run.sh ([-jN] [keyword...]); see that file for the
# verdict vocabulary and scheduling. [slim V86] home-grown backends removed, always
# LLVM.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
