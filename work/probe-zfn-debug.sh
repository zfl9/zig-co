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
break tests/zfn-debug-vars.zig:18
break tests/zfn-debug-vars.zig:20
break tests/zfn-debug-vars.zig:28
run
echo \nBEFORE_YIELD\n
info args
info locals
p a
p b
p c
p total
p fixed
p z_task
continue
echo \nAFTER_RESUME\n
info args
info locals
p c
p total
p fixed
p z_task
p *z_task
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
# first-drive stack parameters before the yield, the frame parameter stays readable on both sides
# of the resume, and the stack parameters have no value after the resume rather than a null load.
section() {
    awk -v name="$1" -v stop="$2" '
        $0 == name { on = 1; next }
        stop != "" && $0 == stop { on = 0 }
        on { print }
    ' "$LOG"
}
before="$(section BEFORE_YIELD AFTER_RESUME)"
after="$(section AFTER_RESUME ORDINARY)"
printf '%s\n' "$before" >"$ROOT/before.txt"
printf '%s\n' "$after" >"$ROOT/after.txt"

for want in 'a = 3' 'b = 4' 'c = 5' 'total = 3' 'fixed = 8'; do
    printf '%s\n' "$before" | grep -qx "$want" || fail "before yield: missing '$want'"
done
printf '%s\n' "$before" | grep -q '^z_task = 0x' || fail "before yield: z_task is not a Task pointer"
for want in 'c = 5' 'total = 3' 'fixed = 8' 'both = 7'; do
    printf '%s\n' "$after" | grep -qx "$want" || fail "after resume: missing frame value '$want'"
done
printf '%s\n' "$after" | grep -q '^z_task = 0x' || fail "after resume: z_task is not a Task pointer"
if printf '%s\n' "$after" | grep -Eq '^(a|b) = (3|4)$'; then
    fail "after resume: stack parameter still reports its first-drive value"
fi
for name in a b; do
    printf '%s\n' "$after" | grep -Eq "^$name = (<optimized out>|<unavailable>|void)$" \
        || fail "after resume: stack parameter $name is not reported unavailable"
done
grep -q '^seed = 5$' "$LOG" || fail "the ordinary control's seed is not readable"
grep -q '^doubled = 10$' "$LOG" || fail "the ordinary control's doubled is not readable"
grep -q '^result = 11$' "$LOG" || fail "the ordinary control's result is not readable"
grep -q 'state = ' "$LOG" || fail "p *z_task did not expose the Task fields"
if grep -q 'No symbol "\(seed\)"' "$LOG"; then
    fail "an ordinary source name is missing"
fi

echo "PASS: stack args first-drive-only, frame control readable after resume, ordinary control readable; log: $LOG"
