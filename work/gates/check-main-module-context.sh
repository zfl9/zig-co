#!/bin/bash
# main-module-context -- the z contract and reserved import name across compilation roots.
#
# `zig test` uses test_runner as `root_mod` while the tested module is `main_mod`, and a
# multi-module build keeps each module's own `@import("this")` while only the main module's
# `ZContext` governs every task. This gate compiles and runs both fixtures with the fork compiler,
# checks that a module named `this` is allowed, and checks that only the reserved `--dep` alias is
# rejected. The compiler must match this tree's source stamp (same refusal as release-lowering).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
# shellcheck source=../lib/source-stamp.sh
source "$SCRIPT_DIR/../lib/source-stamp.sh"

ZIG="$PROJ_ROOT/zig"
STAMP="$(zig_co_source_stamp_path "$PROJ_ROOT")"
if [ ! -f "$STAMP" ]; then
    echo "main-module-context: no source stamp at $STAMP; build stage3 first (./work/build.sh)" >&2
    exit 1
fi
FINGERPRINT="$(zig_co_source_fingerprint "$PROJ_ROOT")"
if [ "$FINGERPRINT" != "$(cat "$STAMP")" ]; then
    echo "main-module-context: stage3 was built from different sources (stamp $(cat "$STAMP"), tree $FINGERPRINT)" >&2
    echo "  rebuild with ./work/build.sh, or the gate would certify an old compiler" >&2
    exit 1
fi

zig_co_use_cache gates/main-module-context/local
SCRATCH="$(zig_co_scratch_dir gate-main-module-context)"
export TMPDIR="$(zig_co_tmpdir)"
FIXTURE="$SCRIPT_DIR/testdata/main-module-context"

failed=0
fail() {
    echo "main-module-context: FAIL -- $1" >&2
    failed=1
}

test_log="$SCRATCH/zig-test.log"
if ! "$ZIG" test "$FIXTURE/zig_test_root.zig" >"$test_log" 2>&1; then
    echo "main-module-context: zig test fixture failed:" >&2
    tail -n 20 "$test_log" >&2
    failed=1
fi

multi_log="$SCRATCH/multi-build.log"
if ! "$ZIG" build-exe --dep dep \
    -Mroot="$FIXTURE/multi_main.zig" -Mdep="$FIXTURE/multi_dep.zig" \
    -femit-bin="$SCRATCH/multi" >"$multi_log" 2>&1; then
    echo "main-module-context: multi-module fixture failed to compile:" >&2
    tail -n 20 "$multi_log" >&2
    failed=1
else
    "$SCRATCH/multi" >"$SCRATCH/multi.out" 2>&1 || fail "multi-module fixture run failed"
    count=$(grep -c '^hook=main$' "$SCRATCH/multi.out" || true)
    [ "$count" = 2 ] || fail "expected two hook=main lines, got $count: $(cat "$SCRATCH/multi.out")"
    if grep -q '^hook=dep$' "$SCRATCH/multi.out"; then
        fail "dependency ZContext.on_finish ran; only main_mod context may govern"
    fi
fi

named_log="$SCRATCH/named-this-build.log"
if ! "$ZIG" build-exe --dep dep \
    -Mthis="$FIXTURE/multi_main.zig" -Mdep="$FIXTURE/multi_dep.zig" \
    -femit-bin="$SCRATCH/named-this" >"$named_log" 2>&1; then
    echo "main-module-context: a module named this was rejected:" >&2
    tail -n 20 "$named_log" >&2
    failed=1
else
    "$SCRATCH/named-this" >"$SCRATCH/named-this.out" 2>&1 || fail "named-this fixture run failed"
    count=$(grep -c '^hook=main$' "$SCRATCH/named-this.out" || true)
    [ "$count" = 2 ] || fail "named-this module expected two hook=main lines, got $count"
fi

reserved_log="$SCRATCH/reserved.log"
if "$ZIG" build-exe --dep this=dep \
    -Mroot="$FIXTURE/multi_main.zig" -Mdep="$FIXTURE/multi_dep.zig" \
    -femit-bin="$SCRATCH/reserved" >"$reserved_log" 2>&1; then
    fail "--dep this was accepted"
elif ! grep -Fq "unable to import as 'this': conflicts with reserved import name" "$reserved_log"; then
    fail "--dep this was rejected without the reserved import name diagnostic"
    tail -n 10 "$reserved_log" >&2
fi

if [ "$failed" -ne 0 ]; then
    exit 1
fi
echo "main-module-context: zig test, multi-module and reserved-name checks passed"
