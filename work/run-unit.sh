#!/bin/bash
# Run the compiler's unit tests through `zig build test-unit`.
#
# Usage:
#   ./work/run-unit.sh              # all unit tests
#   ./work/run-unit.sh z_lowering   # tests matching a filter
#
# Uses the stage3 compiler built by ./work/build.sh and shares the run/log/cache layout.

set -euo pipefail

# shellcheck source=lib/dir.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/dir.sh"
ZIG_SRC="$PROJ_ROOT"
ZIG="$ZIG_SRC/build/stage3/bin/zig"
FILTER="${1:-}"

if [ ! -x "$ZIG" ]; then
    echo "no stage3 compiler at $ZIG; run ./work/build.sh first" >&2
    exit 2
fi

# A run owns one log directory like every other entry point (lib/dir.sh), so the newest-run
# symlink and the keep-newest rule cover this script too: a loose file written straight into work/log
# has no owner that would ever remove it.
#
# Both caches are exported, not passed as flags: `zig build` resolves them once and hands the result
# to the build runner, so a flag would cover the runner's own step and miss whatever the test build
# starts. The global half is the shared stage3 one -- it holds compiler_rt and the C headers, the
# same artifacts the corpus compiles -- while the local half is this consumer's own, because it is
# 400MB of the compiler module's incremental state and every clear is wholesale.
zig_co_use_cache unit/local
mkdir -p "$LOG_ROOT"
PID_FILE="$LOG_ROOT/run-unit.pid"
zig_co_lock "$PID_FILE" unit run
zig_co_run_dir unit "$LOG_ROOT"
LOG_FILE="$RUN_DIR/unit.log"
trap 'rm -f "$PID_FILE"' EXIT
zig_co_run_prune unit "$LOG_ROOT"

# test-unit takes no cross-compilation flags here: the target is the host, so the paths are the ones
# the build system already knows.
args=(build test-unit --summary all)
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
