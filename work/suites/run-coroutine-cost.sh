#!/bin/bash
# run-coroutine-cost.sh -- single entry for tests-probe/coroutine-cost.
#
# The suite measures the z task's memory footprint and its per-resume cost. It lives outside
# the run-probe matrix for three reasons: the readings depend on the optimization level (the
# matrix compiles Debug only), several rows need -lc for the c_allocator baseline, and each
# probe takes its workload from arguments. The numbers and their reading live in
# docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md.
#
# Usage: ./work/suites/run-coroutine-cost.sh [--slow] [keyword...]
#   --slow   also run the DebugAllocator/Debug rows (they cost seconds)
#   keyword  run only probes whose file name contains one of the keywords
#
# Output goes under work/tmp/coroutine-cost/; the repository is not written to. The corpus
# level table additionally needs a logged run, printed at the end of a full pass.

set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../tools/lib/dir.sh
source "$SCRIPT_DIR/../tools/lib/dir.sh"
ZIG="$(zig_co_zig)"
SRC="$PROJ_ROOT/tests-probe/coroutine-cost"
# Scratch only: the binaries are thrown away with the run. The caches are the shared ones -- every
# probe is a native-target compile of the same runtime the corpus uses, so there is nothing to isolate
# -- and putting them here would have made work/tmp hold a cache that nothing trims.
OUT="$(zig_co_scratch_dir coroutine-cost)"
zig_co_use_cache probes/local
CACHE="$ZIG_LOCAL_CACHE_DIR"
GCACHE="$ZIG_GLOBAL_CACHE_DIR"
BIN="$OUT/bin"
RUN_T="${ZIG_CO_RUN_TIMEOUT:-300}"

if [ ! -x "$ZIG" ]; then
    echo "ERROR: compiler not found at $ZIG (build it with ./work/build.sh)" >&2
    exit 2
fi

SLOW=0
FILTER=()
for arg in "$@"; do
    case "$arg" in
        --slow) SLOW=1 ;;
        -h|--help)
            sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) FILTER+=("$arg") ;;
    esac
done

mkdir -p "$BIN"

ran=0
failed=0

selected() {
    local name="$1" keyword
    [ "${#FILTER[@]}" -eq 0 ] && return 0
    for keyword in "${FILTER[@]}"; do
        case "$name" in *"$keyword"*) return 0 ;; esac
    done
    return 1
}

# run_probe <file-stem> <optimization> <libc: yes|no> [argument...]
run_probe() {
    local name="$1" opt="$2" need_libc="$3"
    shift 3
    selected "$name" || return 0

    local bin="$BIN/$name-${opt,,}" extra=()
    [ "$need_libc" = "yes" ] && extra=(-lc)

    echo "== $name ($opt)${*:+ $*}"
    if ! "$ZIG" build-exe "$SRC/$name.zig" -O"$opt" "${extra[@]}" -femit-bin="$bin"; then
        echo "BUILD FAILED: $name" >&2
        failed=$((failed + 1))
        return
    fi
    timeout "$RUN_T" "$bin" "$@"
    local rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "RUN FAILED: $name (rc=$rc)" >&2
        failed=$((failed + 1))
        return
    fi
    ran=$((ran + 1))
}

# Resume: the same-process z/native pair removes the cross-process frequency drift.
run_probe bench-resume ReleaseFast no 5000000 pair
run_probe bench-resume ReleaseSafe no 5000000 pair
run_probe bench-resume Debug        no 5000000 pair

# Late parameter read: a parameter whose only reader runs after every suspend point, so a
# per-reader placement puts its load in the final block and the prologue keeps one field pointer.
run_probe bench-late-param ReleaseFast no 5000000 pair
run_probe bench-late-param Debug        no 5000000 pair

# Task lifecycle: the runtime against a raw alloc/free of the same size.
run_probe bench-spawn ReleaseFast yes 200000 z     c
run_probe bench-spawn ReleaseFast yes 200000 raw48 c
run_probe bench-spawn ReleaseFast yes 200000 z     s
run_probe bench-spawn ReleaseFast yes 200000 raw48 s

# Round-robin working set: one line per live-task count.
run_probe bench-round-robin ReleaseFast yes 10     2000000 s
run_probe bench-round-robin ReleaseFast yes 100    2000000 s
run_probe bench-round-robin ReleaseFast yes 1000   2000000 s
run_probe bench-round-robin ReleaseFast yes 10000  2000000 s
run_probe bench-round-robin ReleaseFast yes 100000 2000000 s

# Wide dispatch: the lowered zfn's jump table against a hand-written 64-case machine.
run_probe bench-wide-dispatch ReleaseFast no 20000 z
run_probe bench-wide-dispatch ReleaseFast no 20000 native

# Loop-switch dispatch: the lowered loop switch against a head switch.
run_probe bench-loop-switch-dispatch ReleaseFast no 20000 z
run_probe bench-loop-switch-dispatch ReleaseFast no 20000 head

# Chain depth: the slope over 1/2/4/8/16 is the per-level cost.
for depth in 1 2 4 8 16; do
    run_probe "chain-depth-$depth" ReleaseFast no 2000000
done

# Per-task RSS for three frame shapes under the two fast allocators.
for shape in minimal medium big; do
    run_probe mem-shapes ReleaseFast yes 200000 s "$shape"
    run_probe mem-shapes ReleaseFast yes 200000 c "$shape"
done

# Head sizes, offsets, ctx growth, and the head layout proposal.
run_probe task-sizes ReleaseFast no
run_probe head-offsets ReleaseFast no
run_probe head-ctx-growth ReleaseFast no
run_probe head-layout-proposal ReleaseFast no
run_probe head-align-cap ReleaseFast no
for head in void u32 u64 array resume-arg big-payload; do
    run_probe "head-result-$head" ReleaseFast no
done

# Where a local lands, and the spawn argument copy.
run_probe local-placement-buffer ReleaseFast no
run_probe local-placement-aggregates ReleaseFast no
run_probe spawn-arg-copy ReleaseFast no

if [ "$SLOW" = "1" ]; then
    # The DebugAllocator's safety metadata and stack traces, and the Debug build's drive cost.
    run_probe bench-spawn Debug yes 100000 z g
    for shape in minimal medium big; do
        run_probe mem-shapes Debug yes 200000 g "$shape"
    done
fi

# The C++ prototype comparison reads the headers of the external ztask tree.
ZTASK="${ZTASK_SRC:-$HOME/ztask/src}"
if [ -f "$ZTASK/z_task.hpp" ]; then
    for src in ztask-size ztask-nest; do
        selected "cpp-$src" || continue
        echo "== cpp-$src (C++ prototype)"
        if ! g++ -std=c++20 -I "$ZTASK" -o "$BIN/$src" "$SRC/cpp/$src.cpp"; then
            echo "BUILD FAILED: cpp-$src" >&2
            failed=$((failed + 1))
            continue
        fi
        if ! "$BIN/$src"; then
            echo "RUN FAILED: cpp-$src" >&2
            failed=$((failed + 1))
            continue
        fi
        ran=$((ran + 1))
    done
else
    echo "== cpp-ztask: skipped (no z_task.hpp; set ZTASK_SRC to the ztask checkout)"
fi

echo "== summary: ran=$ran failed=$failed"
if [ "$SLOW" = "0" ]; then
    echo "   (GPA/Debug rows were skipped; rerun with --slow for them)"
fi
if [ "${#FILTER[@]}" -eq 0 ]; then
    cat <<'EOF'

Corpus-level per-task footprint (needs a full per-case run with the lowering logged):
  ZIG_CO_NO_BATCH=1 ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh
  python3 work/tools/instruments/frame-bytes.py "$(ls -td work/log/run-tests-* | head -1)"
  python3 work/tools/instruments/corpus-footprint.py "$(ls -td work/log/run-tests-* | head -1)"
EOF
fi

[ "$failed" -eq 0 ]
