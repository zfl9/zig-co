#!/usr/bin/env bash
# Gate: the C/C++ optimization level a request actually reaches Clang with.
#
# Usage: ./work/tools/gates/check-c-opt-flags.sh [--zig PATH]
#
# A module has four coarse modes and Clang has a dozen levels, so the mapping is a decision rather
# than a translation, and it has no symptom that any other check would see: a C source compiled at the
# wrong level still links, still runs, and still passes every z test. What it loses is the difference
# between O1, O2 and O3, which is exactly what a user asking for `-O2` wants and what the cached
# object key cannot tell apart either.
#
# Two layers are checked, because they decide separately:
#
#  1. `zig cc -O<level>` must reach Clang as that same level. The spelling is forwarded as written,
#     so two cases move Clang's way rather than ours: `-O0` and `-Og` are different levels to the
#     driver, and `-O4` arrives as itself and is translated by the driver to `-O3`.
#  2. a module mode must reach it as the level this fork promises: ReleaseFast -O3,
#     ReleaseSafe -O2, ReleaseSmall -Os, Debug -O0. This is the path `zig build` takes as well -- it
#     passes `-OReleaseFast` to the child compilation, which arrives here through `addCCArgs`.
#
# `--zig` exists so the checks can be pointed at a mutated compiler; a gate whose failing shape has
# never been seen is not yet a gate.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
ZIG="$ROOT_DIR/zig"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --zig)
            shift
            ZIG="${1:-}"
            if [ -z "$ZIG" ]; then
                echo "usage: $0 [--zig PATH]" >&2
                exit 2
            fi
            ;;
        *) echo "usage: $0 [--zig PATH]" >&2; exit 2 ;;
    esac
    shift
done

SCRATCH="$ROOT_DIR/work/tmp/gate-c-opt-flags"
rm -rf "$SCRATCH"
mkdir -p "$SCRATCH/cache" "$SCRATCH/global"
export ZIG_LOCAL_CACHE_DIR="$SCRATCH/cache"
export ZIG_GLOBAL_CACHE_DIR="$SCRATCH/global"

# The bodies matter twice over: a function that folded away entirely at one level would hide a wrong
# level, and the same functions are then *run*, so a level that reaches Clang with a broken argument
# list fails here rather than in a user's build. `main` exists only in the standalone copy, because
# the Zig root supplies the entry point for the linked one.
cat > "$SCRATCH/probe.c" <<'C'
int f(int x) { return x * 3 + 1; }
int g(int x) { return f(x) + f(x + 1); }
int main(void) { return g(1) == 11 ? 0 : 1; }
C
cat > "$SCRATCH/lib.c" <<'C'
int f(int x) { return x * 3 + 1; }
int g(int x) { return f(x) + f(x + 1); }
C
cat > "$SCRATCH/root.zig" <<'ZIG'
const std = @import("std");

extern fn g(x: c_int) c_int;

pub fn main() void {
    std.process.exit(if (g(1) == 11) 0 else 1);
}
ZIG

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Last `-O` level on the Clang invocation for the probe, for a given driver argument list.
cc_level() {
    local out
    out="$("$ZIG" cc "$@" -### -c "$SCRATCH/probe.c" 2>&1)" || return 1
    printf '%s\n' "$out" | grep -- '-cc1' | grep -o -- '-O[0-9A-Za-z]*' | tail -1
}

while read -r flag want; do
    got="$(cc_level "-$flag")" || fail "'zig cc -$flag' produced no Clang invocation"
    [ "$got" = "$want" ] || fail "'zig cc -$flag' reaches Clang as '$got', expected '$want'"
done <<'TABLE'
O0 -O0
O1 -O1
O2 -O2
O3 -O3
O4 -O3
Ofast -Ofast
Og -Og
Os -Os
Oz -Oz
TABLE

# The spelling has to survive to the cached object key: rewriting `-O4` (or any alias) into the level
# it means would collapse the two requests onto one cache entry and lose what the caller asked for.
# The control right after it is what makes the count trustworthy -- the same spelling twice must stay
# one entry, so an entry per spelling means the argument list carried the difference.
rm -rf "$SCRATCH/cache"
mkdir -p "$SCRATCH/cache"
# `-Wno-deprecated` keeps the log quiet about a diagnostic this gate is not testing; it is added to
# both invocations, so the spelling stays the only difference between them.
"$ZIG" cc -O3 -Wno-deprecated -c "$SCRATCH/probe.c" -o "$SCRATCH/key_o3.o"
"$ZIG" cc -O4 -Wno-deprecated -c "$SCRATCH/probe.c" -o "$SCRATCH/key_o4.o"
entries_two=$(find "$SCRATCH/cache" -name '*.o' | wc -l)
[ "$entries_two" -eq 2 ] || fail "'zig cc -O3' and '-O4' share a cache entry ($entries_two, expected 2): the spelling was rewritten"
"$ZIG" cc -O3 -Wno-deprecated -c "$SCRATCH/probe.c" -o "$SCRATCH/key_o3_again.o"
entries_one=$(find "$SCRATCH/cache" -name '*.o' | wc -l)
[ "$entries_one" -eq 2 ] || fail "repeating one spelling added a cache entry ($entries_one), so the count above proves nothing"

# One fresh local cache per mode: a cached C object prints no Clang line at all, and the check would
# then pass by comparing an empty string.
while read -r mode want; do
    rm -rf "$SCRATCH/cache" "$SCRATCH/mode-$mode"
    mkdir -p "$SCRATCH/cache"
    line="$("$ZIG" build-exe "$SCRATCH/root.zig" "$SCRATCH/probe.c" "-O$mode" --verbose-cc \
        -femit-bin="$SCRATCH/mode-$mode" 2>&1 | grep 'probe\.c' || true)"
    [ -n "$line" ] || fail "'build-exe -O$mode' printed no Clang line for the C source"
    got="$(printf '%s\n' "$line" | grep -o -- '-O[0-9A-Za-z]*' | tail -1)"
    [ "$got" = "$want" ] || fail "'build-exe -O$mode' compiles C at '$got', expected '$want'"
done <<'MODES'
ReleaseFast -O3
ReleaseSafe -O2
ReleaseSmall -Os
Debug -O0
MODES

# The levels are only half the story: the forwarded arguments have to leave a working compile behind,
# which is the part no flag table can see. Both roads are exercised -- the passthrough driver and the
# module mode that `zig build` also reaches.
rm -rf "$SCRATCH/cache"
mkdir -p "$SCRATCH/cache"
"$ZIG" cc -O2 "$SCRATCH/probe.c" -o "$SCRATCH/cc_probe" || fail "'zig cc -O2' failed to build the probe"
"$SCRATCH/cc_probe" || fail "the program 'zig cc -O2' built returned a wrong answer"

rm -rf "$SCRATCH/cache"
mkdir -p "$SCRATCH/cache"
"$ZIG" build-exe "$SCRATCH/root.zig" "$SCRATCH/lib.c" -OReleaseFast \
    -femit-bin="$SCRATCH/linked" || fail "'build-exe -OReleaseFast' failed to build the linked probe"
"$SCRATCH/linked" || fail "the program 'build-exe -OReleaseFast' built returned a wrong answer"

echo "c opt flags: OK (cc levels forwarded, ReleaseFast -O3, ReleaseSafe -O2, ReleaseSmall -Os, Debug -O0, both roads run)"
