#!/bin/bash
# run-probe.sh -- tests-probe/ probe matrix (forward mode).
# Thin wrapper over work/run.sh [-jN] [keyword...]; verdicts are triaged as documentation.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-probe"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
