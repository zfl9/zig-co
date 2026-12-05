#!/bin/bash
# probe-zfn-debug.sh -- end-to-end gdb check for the zfn debug corpus.
#
# This is an on-demand probe, not a default gate: gdb output is version-dependent, so the
# authoritative check is the IR gate (`work/gates/check-zfn-debug-info.py`). The probe builds
# `tests/zfn-debug-vars.zig` with the stage3 compiler and asks gdb for the source names and values
# before the yield, after the resume, and in the ordinary-function control.
#
# Usage: ./work/probe-zfn-debug.sh
# Exit: 0 pass (or SKIP when gdb is absent), 1 failure.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
ZIG="$(zig_co_zig)"
ROOT="$PROJ_ROOT/work/tmp/scratch/probe-zfn-debug"
BIN="$ROOT/zfn-debug-vars"
CMD="$ROOT/gdb.cmd"
LOG="$ROOT/gdb.log"
SRC="$PROJ_ROOT/tests/zfn-debug-vars.zig"

if ! command -v gdb >/dev/null 2>&1; then
    echo "SKIP: gdb not found"
    exit 0
fi
if [ ! -x "$ZIG" ]; then
    echo "ERROR: compiler not found at $ZIG (build it with ./work/build.sh)" >&2
    exit 1
fi

rm -rf "$ROOT"
mkdir -p "$ROOT"
zig_co_use_cache probes/local >/dev/null

if ! "$ZIG" build-exe "$SRC" -femit-bin="$BIN" >"$ROOT/build.log" 2>&1; then
    echo "FAIL: probe build failed; see $ROOT/build.log" >&2
    exit 1
fi

cat >"$CMD" <<'GDB'
set pagination off
set confirm off
break tests/zfn-debug-vars.zig:16
break tests/zfn-debug-vars.zig:17
break tests/zfn-debug-vars.zig:25
run
echo \nBEFORE_YIELD\n
info args
info locals
p a
p b
p total
p fixed
p z_task
continue
echo \nAFTER_RESUME\n
info args
info locals
p a
p b
p total
p fixed
p z_task
p *z_task
p (*z_frame)
continue
echo \nORDINARY\n
info args
info locals
p seed
p doubled
p result
continue
GDB

if ! gdb -q -nx -batch -x "$CMD" "$BIN" >"$LOG" 2>&1; then
    echo "FAIL: gdb exited nonzero; see $LOG" >&2
    exit 1
fi

fail() {
    echo "FAIL: $*" >&2
    echo "log: $LOG" >&2
    exit 1
}

# The names and values are the contract; gdb's exact layout is not. `info args` must name the
# user parameters, and the two source locals must be readable on both sides of the resume.
[ "$(grep -c '^a = 3$' "$LOG")" -ge 2 ] || fail "a is not readable before and after the yield"
[ "$(grep -c '^b = 4$' "$LOG")" -ge 2 ] || fail "b is not readable before and after the yield"
[ "$(grep -c '^total = 3$' "$LOG")" -ge 2 ] || fail "total is not readable before and after the yield"
[ "$(grep -c '^fixed = 8$' "$LOG")" -ge 2 ] || fail "fixed is not readable before and after the yield"
[ "$(grep -c '^z_task = 0x' "$LOG")" -ge 2 ] || fail "z_task is not readable before and after the yield"
grep -q '^seed = 5$' "$LOG" || fail "the ordinary control's seed is not readable"
grep -q '^doubled = 10$' "$LOG" || fail "the ordinary control's doubled is not readable"
grep -q '^result = 11$' "$LOG" || fail "the ordinary control's result is not readable"
grep -q 'state = ' "$LOG" || fail "p *z_task did not expose the Task fields"
if grep -q 'No symbol "\(a\|b\|total\|fixed\|z_task\|seed\)"' "$LOG"; then
    fail "a source name is missing"
fi

echo "PASS: zfn args/locals/z_task and the ordinary control are readable; log: $LOG"
