#!/bin/bash
# Gate: the emitted-body verifier has teeth, and its refusals name what failed.
#
# Usage: ./work/tools/gates/check-zverifier-teeth.sh [--zig PATH]
#
# `checkEmittedBody` exists to turn a structural mistake in the pass's own output into a classified
# failure instead of a broken module handed to the backend. That is a claim about behaviour nobody sees on a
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
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
ZIG="$PROJ_ROOT/zig"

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

SCRATCH="$(zig_co_scratch_dir gate-zverifier-teeth)"
# Its own caches, both halves. The global one matters as much as the local one: a module's ZIR is
# cached under a key that hashes its sources and the flags, and every zfn body in those sources was
# rewritten by the injection -- the environment variable that selects it is not part of the key. A
# shared global would therefore hold the injected analysis of std.ztask under the same key stage3
# uses, and every compile in the tree that imports std would spend its time re-analysing a module
# whose cached copy no longer matches its own digest.
zig_co_use_cache gates/zverifier/local gates/zverifier/global
CASE="$PROJ_ROOT/tests/control-yield-in-loop.zig"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

# Field 1 is the mutation name the emitter understands, field 2 is the wording its refusal must
# carry. `drop-label` is the odd one: a branch whose target has no block is not a shape the pass can
# refuse, so it aborts through `abortCompilation` and the assertion is the invariant's own name.
#
# The four injections and the clean control compile the same case under five different compilers, so
# they are independent and run side by side: five sequential compiles cost ~15s, none of which is
# waiting on anything. The status is written to a file rather than inspected in the subshell, because
# a failure inside one would exit only that subshell.
mutations=()
wants=()
while read -r mutation want; do
    mutations+=("$mutation")
    wants+=("$want")
done <<'TABLE'
duplicate emit-verify-duplicate
drop-label branch target without a label block
dominance emit-verify-dominance
align emit-verify-slot-align
TABLE
for mutation in "${mutations[@]}"; do
    # Each injection gets its own local cache: five compilers sharing one directory is a question this
    # gate is not asking, and a refusal that arrives as a cache race would be indistinguishable from
    # the refusal being tested. The directories are stable rather than per-run, so the compiler_rt and
    # std objects a second run needs are already there; only the case itself recompiles.
    inject_cache="$(zig_co_cache "gates/zverifier/inject-$mutation/local")"
    (
        rc=0
        out=$( ZIG_CO_ZVERIFY_MUTATE="$mutation" ZIG_LOCAL_CACHE_DIR="$inject_cache" \
                   "$ZIG" build-exe "$CASE" \
                   --zig-lib-dir "$PROJ_ROOT/lib" \
                   -femit-bin="$SCRATCH/$mutation" 2>&1 ) || rc=$?
        printf '%s\n' "$out" >"$SCRATCH/out-$mutation"
        printf '%s\n' "$rc" >"$SCRATCH/rc-$mutation"
    ) &
done
# The control: no injection, same case, same compiler. Without it a verifier that refuses everything
# under every condition would satisfy the loop below.
(
    rc=0
    "$ZIG" build-exe "$CASE" --zig-lib-dir "$PROJ_ROOT/lib" \
        -femit-bin="$SCRATCH/clean" >"$SCRATCH/out-clean" 2>&1 || rc=$?
    printf '%s\n' "$rc" >"$SCRATCH/rc-clean"
) &
wait

for index in "${!mutations[@]}"; do
    mutation="${mutations[$index]}"
    want="${wants[$index]}"
    [ "$(cat "$SCRATCH/rc-$mutation")" -ne 0 ] ||
        fail "injection '$mutation' compiled: the verifier did not reject the body it was given"
    case "$(cat "$SCRATCH/out-$mutation")" in
        *"$want"*) ;;
        *)
            echo "--- output of the '$mutation' run ---" >&2
            head -20 "$SCRATCH/out-$mutation" >&2
            fail "injection '$mutation' was rejected without naming '$want'"
            ;;
    esac
done
[ "$(cat "$SCRATCH/rc-clean")" -eq 0 ] ||
    { echo "--- output of the clean control ---" >&2; head -20 "$SCRATCH/out-clean" >&2
      fail "the same case does not compile without an injection"; }
"$SCRATCH/clean" >/dev/null 2>&1 || fail "the case compiled without an injection but did not run"

echo "zverifier teeth OK: 4 injections named, control compiles and runs"
