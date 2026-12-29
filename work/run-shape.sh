#!/bin/bash
# run-shape.sh -- generate, run and report the shape matrix through shape-matrix.py.
#
# The 12 x 13 shape grid is generated into gitignored tests-shape/ and run through run.sh; `report`
# requires every cell to pass. Keyword runs cover only part of the grid and skip the verdict.
# Defaults ZIG_CO_ZFLAGS to `--debug-log z_lowering`; set it to override.

set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
TOOL="$SCRIPT_DIR/shape-matrix.py"
export ZIG_CO_SUITE_DIR="tests-shape"
export ZIG_CO_SUITE_MODE="forward"
if [ -z "${ZIG_CO_ZFLAGS:-}" ]; then
    export ZIG_CO_ZFLAGS="--debug-log z_lowering"
fi
python3 "$TOOL" gen || exit 1
"$SCRIPT_DIR/run.sh" "$@"
engine_rc=$?
if [ "$#" -gt 0 ]; then
    echo "shape verdict skipped: a keyword run covers part of the matrix, not the promise" >&2
    exit "$engine_rc"
fi
python3 "$TOOL" report
