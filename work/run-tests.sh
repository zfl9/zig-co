#!/bin/bash
# run-tests.sh -- tests/ acceptance matrix (cases must compile and run clean).
# The Python generator groups cases sharing one ZTaskContext into hidden batch roots; run.sh
# compiles each unit once and still runs every case in its own process. The plan is the only thing
# the engine sees: it does not parse Zig or know why a unit carries several cases.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Directory contract and the project root, from the one implementation every entry point uses.
# shellcheck source=tools/lib/dir.sh
source "$SCRIPT_DIR/tools/lib/dir.sh"

# Per-case instruments (frame-bytes, corpus-footprint, loop-census) read one compile log per case.
# A batch unit would put several cases in one log, so they opt out of generation explicitly.
if [ "${ZIG_CO_NO_BATCH:-}" = "1" ]; then
    export ZIG_CO_SUITE_DIR="tests"
    export ZIG_CO_SUITE_MODE="forward"
    exec "$SCRIPT_DIR/run.sh" "$@"
fi

mkdir -p "$TMP_ROOT/transient"
PLAN_DIR="$(mktemp -d "$TMP_ROOT/transient/case-plan.XXXXXX")"
PLAN="$PLAN_DIR/plan.tsv"
python3 "$SCRIPT_DIR/tools/gen-case-batches.py" \
    --root-dir "$PROJ_ROOT/tests" \
    --plan "$PLAN"

export ZIG_CO_SUITE_PLAN="$PLAN"
export ZIG_CO_SUITE_DIR="tests"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
