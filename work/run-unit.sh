#!/usr/bin/env bash
# Run the unit tests that live inside the modified compiler sources (work/zig-src/src/**).
#
# Why this exists next to the corpus: tests/ drives whole programs through the built compiler, so it
# only reaches the lowering decisions that some source shape happens to produce, and a wrong decision
# can still pass when the runtime result survives by luck (a stack slot that happens to hold the value
# again after a suspension). A unit test pins the decision itself, including the boundaries no source
# shape reaches: an empty group, a repeated rank, an instruction that must not count as a writer.
#
# Usage:
#   ./work/run-unit.sh              # every unit test of the compiler sources
#   ./work/run-unit.sh z_lower      # only tests whose qualified name matches the filter
#
# Reuses the stage3 compiler that ./work/build.sh produced; it does not build one.
set -euo pipefail

PROJ_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ZIG_SRC="$PROJ_ROOT/work/zig-src"
ZIG="$ZIG_SRC/build/stage3/bin/zig"
FILTER="${1:-}"

if [ ! -x "$ZIG" ]; then
    echo "no stage3 compiler at $ZIG; run ./work/build.sh first" >&2
    exit 2
fi

# The test build pulls the whole compiler module, so keep its (large) cache out of the source tree.
# work/log is gitignored, which is also why the numbers a run prints have to be recorded in docs.
# The cache stays separate from the build and case caches (different invalidation events, and
# every clear is wholesale), so it gets its own budget: 5G, because the measured steady state is
# ~3.7G and anything at or under 4G would wipe the whole-compiler test build on nearly every run.
CACHE_DIR="$PROJ_ROOT/work/log/zig-cache-unit"
LOG="$PROJ_ROOT/work/log/run-unit-$(date +%m%d-%H%M%S).log"
mkdir -p "$CACHE_DIR"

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
( cd "$ZIG_SRC" && "$ZIG" "${args[@]}" ) >"$LOG" 2>&1 || rc=$?

grep -m1 "tests passed\|tests failed\|Build Summary" "$LOG" || true
if [ "$rc" -ne 0 ]; then
    echo "==== UNIT FAILED (rc=$rc) - log: $LOG ===="
    exit "$rc"
fi
echo "==== UNIT OK - log: $LOG ===="
