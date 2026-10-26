#!/usr/bin/env bash
# Gate: the emitted-body verifier has teeth, and its refusals name what failed.
#
# Usage: ./work/tools/check-zverifier-teeth.sh [--zig PATH]
#
# `verifyEmittedBody` exists to turn a structural mistake in the pass's own output into a decline
# instead of a broken module handed to the backend. That is a claim about behaviour nobody sees on a
# working tree: every case passes, so nothing distinguishes a verifier that checks from one that
# returns true. This gate asks it to bite by planting one defect per run and reading which check
# named it.
#
# Two things are asserted per injection, and the second is the one that rots quietly:
#
#  1. the compilation fails -- a verifier that ignores the defect would produce a binary;
#  2. the message names the specific check -- a verifier that fails for the wrong reason is no
#     better than one that passes, and a message saying only "emit" would send the reader looking
#     for a missing feature instead of a misordered body.
#
# Without an injection the same case must compile *and run*, so a tree whose verifier rejects
# everything does not pass either.
#
# The case is `tests/control-yield-in-loop.zig`: a real z body with a loop container, a yield and a
# frame, so the emitted body has labels, branches and slot pointers for the injections to damage.
#
# `--zig` exists so the gate can be pointed at a mutated compiler; a gate whose failing shape has
# never been seen is not yet a gate.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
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

SCRATCH="$ROOT_DIR/work/tmp/gate-zverifier-teeth"
rm -rf "$SCRATCH"
mkdir -p "$SCRATCH"
CASE="$ROOT_DIR/tests/control-yield-in-loop.zig"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Field 1 is the mutation name the emitter understands, field 2 is the wording its refusal must
# carry. `drop-label` is the odd one: a branch whose target has no block is not a shape the pass can
# decline, so it aborts through `gateFail` and the assertion is the invariant's own name.
while read -r mutation want; do
    out="$(
        ZIG_CO_ZVERIFY_MUTATE="$mutation" "$ZIG" build-exe "$CASE" \
            --zig-lib-dir "$ROOT_DIR/work/zig-src/lib" \
            -femit-bin="$SCRATCH/$mutation" 2>&1
    )" && fail "injection '$mutation' compiled: the verifier did not reject the body it was given"
    case "$out" in
        *"$want"*) ;;
        *)
            echo "--- output of the '$mutation' run ---" >&2
            printf '%s\n' "$out" | head -20 >&2
            fail "injection '$mutation' was rejected without naming '$want'"
            ;;
    esac
done <<'TABLE'
duplicate emit-verify-duplicate
drop-label branch target without a label block
dominance emit-verify-dominance
align emit-verify-slot-align
TABLE

# The control: no injection, same case, same compiler. Without this a verifier that refuses
# everything under every condition would satisfy the loop above.
"$ZIG" build-exe "$CASE" --zig-lib-dir "$ROOT_DIR/work/zig-src/lib" \
    -femit-bin="$SCRATCH/clean" >/dev/null 2>&1 ||
    fail "the same case does not compile without an injection"
"$SCRATCH/clean" >/dev/null 2>&1 || fail "the case compiled without an injection but did not run"

echo "zverifier teeth OK: 4 injections named, control compiles and runs"
