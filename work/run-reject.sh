#!/bin/bash
# run-reject.sh -- tests-reject/ expected-rejection matrix (cases must be rejected at
# compile time). Thin suite wrapper over work/run.sh ([-jN] [keyword...]); see that
# file for the verdict vocabulary and scheduling.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-reject"
export ZIG_CO_SUITE_MODE="reverse"
exec "$SCRIPT_DIR/run.sh" "$@"
