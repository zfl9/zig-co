#!/bin/bash
# run-tests.sh -- tests/ acceptance matrix (cases must compile and run clean).
# The Python generator groups cases sharing one ZContext into hidden batch roots; run.sh
# compiles each unit once and still runs every case in its own process. The plan is the only thing
# the engine sees: it does not parse Zig or know why a unit carries several cases.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Directory contract and the project root, from the one implementation every entry point uses.
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
# shellcheck source=lib/optimize-mode.sh
source "$SCRIPT_DIR/lib/optimize-mode.sh"

# The plan is generated before the engine starts, and the generator decides which cases the
# optimize mode leaves out. Both sides read ZIG_CO_ZFLAGS through one helper, so the mode the plan
# is built for cannot disagree with the mode the units are compiled with.
# shellcheck disable=SC2206  # intentional word splitting, the engine builds its array the same way
zflags=(${ZIG_CO_ZFLAGS:-})
OPT_MODE="$(zig_co_optimize_mode "${zflags[@]}")" || exit 2

zig_co_tmpdir
PLAN_DIR="$(mktemp -d "$TMPDIR/case-plan.XXXXXX")"
PLAN="$PLAN_DIR/plan.tsv"
GEN_ARGS=(--root-dir "$PROJ_ROOT/tests" --plan "$PLAN" --optimize-mode "$OPT_MODE")
# Per-case instruments (frame-bytes, corpus-footprint, loop-census) read one compile log per case.
# A batch unit would put several cases in one log, so they ask for one unit per case -- but they
# still go through the generator, so the scope rule and the accounting stay on one path.
if [ "${ZIG_CO_NO_BATCH:-}" = "1" ]; then
    GEN_ARGS+=(--no-batch)
fi
python3 "$SCRIPT_DIR/gen-case-batches.py" "${GEN_ARGS[@]}"

export ZIG_CO_SUITE_PLAN="$PLAN"
export ZIG_CO_SUITE_DIR="tests"
export ZIG_CO_SUITE_MODE="forward"
exec "$SCRIPT_DIR/run.sh" "$@"
