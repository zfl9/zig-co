#!/bin/bash
# release-lowering.sh -- the pass's own self-checks in the AIR shapes the default matrix never builds.
#
# `run-tests.sh` and every pin compile Debug with debug info on. Two independent knobs change the AIR
# the lowering pass sees, and neither is covered by any other gate:
#
#   * runtime safety off (`-OReleaseFast`) empties an exhaustive switch's else body (`Sema` writes
#     `else_body = &.{}` when there is no else prong and `wantSafety()` is false);
#   * a stripped module (`-fstrip`, implied by `-OReleaseSmall`) makes `Sema.zirDbgStmt` emit no
#     `dbg_stmt` at all, so a run boundary that the emitted-body edge check derives from a line mark
#     disappears.
#
# Both shapes reach `EmittedBody.assertGraphEdges`, whose job is to abort rather than let a wrong
# frame through, so a lowering change that only looks right in Debug fails the user's release build
# with a compiler crash. The cases below are the shapes that found one each: the zero-width
# loop-switch fold (three spellings) and a cleanup body whose first member is the `block` around a
# labeled switch. Each is compiled in the two mode axes above; running the binary adds nothing,
# because the subject is the body the pass commits, not the program's result.
#
# The compiler must be built from this tree: a stale stage3 would check an old pass and report a
# verdict about code nobody changed. That is the same refusal `run.sh` makes before a matrix.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
# shellcheck source=../lib/source-stamp.sh
source "$SCRIPT_DIR/../lib/source-stamp.sh"

ZIG="$PROJ_ROOT/zig"
STAMP="$(zig_co_source_stamp_path "$PROJ_ROOT")"
if [ ! -f "$STAMP" ]; then
    echo "release-lowering: no source stamp at $STAMP; build stage3 first (./work/build.sh)" >&2
    exit 1
fi
FINGERPRINT="$(zig_co_source_fingerprint "$PROJ_ROOT")"
if [ "$FINGERPRINT" != "$(cat "$STAMP")" ]; then
    echo "release-lowering: stage3 was built from different sources (stamp $(cat "$STAMP"), tree $FINGERPRINT)" >&2
    echo "  rebuild with ./work/build.sh, or the gate would certify an old pass" >&2
    exit 1
fi

zig_co_use_cache gates/release-lowering/local
SCRATCH="$(zig_co_scratch_dir gate-release-lowering)"
export TMPDIR="$(zig_co_tmpdir)"

# One entry per shape, with the reason it is pinned. The list is deliberately short: this gate
# covers the *modes* no other surface builds, not the corpus.
CASES=(
    zst-loop-switch-one-enum          # zero-width loop-switch fold: safety-off else body is empty
    zst-loop-switch-one-enum-suspend  # same fold, with a suspension inside the case body
    zst-loop-switch-u0-range          # same fold, range case instead of an item
    cancel-cleanup-labeled-switch     # cleanup entry: stripped AIR has no dbg_stmt to stop the chain
    zfn-loop-switch-break-value       # valued loop-switch block join: safety-off empty else arm is dead
)
MODES=(
    -fstrip           # stripped module, Debug safety: no dbg_stmt in the AIR
    -OReleaseFast     # safety off: an exhaustive switch keeps no else body
)

failed=0
for case_name in "${CASES[@]}"; do
    for mode in "${MODES[@]}"; do
        log="$SCRATCH/$case_name.$mode.log"
        if "$ZIG" build-exe "$mode" -fno-emit-bin "$PROJ_ROOT/tests/$case_name.zig" >"$log" 2>&1; then
            continue
        fi
        echo "release-lowering: $case_name $mode failed to compile:" >&2
        tail -n 20 "$log" >&2
        failed=1
    done
done

# Batch root x strip x safety off. The root and its imported case each declare a ZContext, and the
# case is reached through the dispatcher's function pointer. This shape pins the UserRet side table's
# two key spaces: a declaration nav index and another zfn's function index are independent number
# spaces, and a table that stores both in one map lets a nav entry overwrite a function entry, after
# which the hidden result pointer takes the leaf's type. The wrong type still compiles; only running
# the binary shows it, so this axis compiles *and runs* the root. A frozen copy of the case is
# required because a batch root's imports must stay inside its module path.
BATCH_ROOT="$SCRIPT_DIR/testdata/release-lowering/batch-root/root.zig"
BATCH_CASE=string-slice-cross
BATCH_MODES=(
    "-OReleaseFast -fstrip"
    "-OReleaseSmall"
)
batch_index=0
for mode in "${BATCH_MODES[@]}"; do
    batch_index=$((batch_index + 1))
    bin="$SCRATCH/batch-root-$batch_index"
    log="$SCRATCH/batch-root-$batch_index.log"
    # shellcheck disable=SC2086 # the mode string is the flag list build-exe takes
    if ! "$ZIG" build-exe $mode -femit-bin="$bin" "$BATCH_ROOT" >"$log" 2>&1; then
        echo "release-lowering: batch root $mode failed to compile:" >&2
        tail -n 20 "$log" >&2
        failed=1
        continue
    fi
    if ! "$bin" "$BATCH_CASE" >>"$log" 2>&1; then
        echo "release-lowering: batch root $mode failed to run $BATCH_CASE (UserRet mismatch):" >&2
        tail -n 20 "$log" >&2
        failed=1
    fi
done

if [ "$failed" -ne 0 ]; then
    echo "release-lowering: RED -- the pass's self-checks or the batch-root UserRet run rejected the stripped/safety-off AIR (${#CASES[@]} cases x ${#MODES[@]} modes, ${#BATCH_MODES[@]} batch-root modes)"
    exit 1
fi
echo "release-lowering: ${#CASES[@]} case(s) x ${#MODES[@]} mode(s) compiled, ${#BATCH_MODES[@]} batch root mode(s) run"
