#!/usr/bin/env bash
# Run the unit tests that live inside the modified compiler sources (src/**, lib/std/**).
#
# Why this exists next to the corpus: tests/ drives whole programs through the built compiler, so it
# only reaches the lowering decisions that some source shape happens to produce, and a wrong decision
# can still pass when the runtime result survives by luck (a stack slot that happens to hold the value
# again after a suspension). A unit test pins the decision itself, including the boundaries no source
# shape reaches: an empty group, a repeated rank, an instruction that must not count as a writer.
#
# Usage:
#   ./work/run-unit.sh              # every unit test of the compiler sources
#   ./work/run-unit.sh z_lowering  # only tests whose qualified name matches the filter
#
# Reuses the stage3 compiler that ./work/build.sh produced; it does not build one.
set -euo pipefail

PROJ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZIG_SRC="$PROJ_ROOT"
ZIG="$ZIG_SRC/build/stage3/bin/zig"
FILTER="${1:-}"

if [ ! -x "$ZIG" ]; then
    echo "no stage3 compiler at $ZIG; run ./work/build.sh first" >&2
    exit 2
fi

# The test build pulls the whole compiler module, so keep its (large) cache out of the source tree.
# work/log is gitignored, which is also why the numbers a run prints have to be recorded in docs.
# A run owns one log directory like every other entry point (tools/lib/log-run.sh), so the
# newest-run symlink and the keep-newest rule cover this script too: a loose file written straight
# into work/log has no owner that would ever remove it.
# The cache stays separate from the build and case caches (different invalidation events, and
# every clear is wholesale), so it gets its own budget: 5G, because the measured steady state is
# ~3.7G and anything at or under 4G would wipe the whole-compiler test build on nearly every run.
CACHE_DIR="$PROJ_ROOT/work/cache/unit"
mkdir -p "$CACHE_DIR"

LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
PID_FILE="$LOG_DIR/run-unit.pid"
# shellcheck source=tools/lib/log-run.sh
source "$PROJ_ROOT/work/tools/lib/log-run.sh"
if [ -s "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE" 2>/dev/null)" 2>/dev/null; then
    echo "ERROR: a unit run is already going (pid $(cat "$PID_FILE")); wait for it." >&2
    exit 2
fi
zig_co_run_dir unit "$LOG_DIR"
LOG_FILE="$RUN_DIR/unit.log"
echo $$ > "$PID_FILE"
trap 'rm -f "$PID_FILE"' EXIT
zig_co_run_prune unit "$LOG_DIR"

trim_cache() {
    local dir="$1" budget_m="$2" used
    [ -d "$dir" ] || return 0
    [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ] && return 0
    used=$(du -sm "$dir" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$budget_m" ]; then
        echo "=== cache clear: $dir ${used}M > ${budget_m}M, rebuild wholesale ==="
        rm -rf "$dir"; mkdir -p "$dir"
    fi
}
trim_cache "$CACHE_DIR" "${ZIG_CO_UNIT_CACHE_BUDGET_M:-5120}"

args=(build test-unit --summary all --cache-dir "$CACHE_DIR")
if [ -n "$FILTER" ]; then
    args+=("-Dtest-filter=$FILTER")
fi

rc=0
( cd "$ZIG_SRC" && "$ZIG" "${args[@]}" ) >"$LOG_FILE" 2>&1 || rc=$?

grep -m1 "tests passed\|tests failed\|Build Summary" "$LOG_FILE" || true
if [ "$rc" -ne 0 ]; then
    echo "==== UNIT FAILED (rc=$rc) - log: $LOG_FILE ===="
    exit "$rc"
fi
echo "==== UNIT OK - log: $LOG_FILE ===="
