#!/bin/bash
# run-reject.sh -- tests-reject/ expected-rejection matrix (reverse mode).
# Thin wrapper over work/run.sh [-jN] [keyword...].

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZIG_CO_SUITE_DIR="tests-reject"
export ZIG_CO_SUITE_MODE="reverse"
exec "$SCRIPT_DIR/run.sh" "$@"
