#!/usr/bin/env bash
# Gate: `zig build` prints its full summary by default, and stays quiet when asked to.
#
# Usage: ./work/tools/gates/check-build-summary-default.sh [--zig PATH]
#
# The default lives in one word of the build runner, and when it regresses nothing else notices: a
# plain `zig build` that succeeded silently *is* the upstream behaviour, so the whole matrix and
# every other gate stay green while this fork's stated default is gone. The checks below read what
# the user sees rather than what the source says:
#
#  1. a successful `zig build` prints `Build Summary` even though every step succeeded;
#  2. `--summary failures` and `--summary none` are still silent on that same build;
#  3. `zig build --help` no longer calls `failures` the default.
#
# `--zig` exists so the checks can be pointed at a mutated runner: the driver reads the runner from
# the installed lib tree at build time, so editing that copy and re-running this gate is the cheap
# way to watch it fail -- a gate whose failing shape has never been seen is not yet a gate.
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

# Its own caches: the point is the runner's own output, and a shared cache would make this gate
# depend on whatever else ran before it. The fixture is copied rather than built in place so the
# tracked testdata directory is never written to.
FIXTURE="$SCRIPT_DIR/testdata/build-summary/build.zig"
SCRATCH="$ROOT_DIR/work/tmp/gate-build-summary"
rm -rf "$SCRATCH"
mkdir -p "$SCRATCH/cache" "$SCRATCH/global"
cp "$FIXTURE" "$SCRATCH/build.zig"
cd "$SCRATCH"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

run_build() {
    "$ZIG" build --cache-dir "$SCRATCH/cache" --global-cache-dir "$SCRATCH/global" "$@" 2>&1
}

default_out="$(run_build)" || fail "the default 'zig build' failed"
case "$default_out" in
    *"Build Summary"*) ;;
    *) fail "the default 'zig build' printed no summary; output was: $default_out" ;;
esac

quiet_out="$(run_build --summary failures)"
[ -z "$quiet_out" ] || fail "'--summary failures' printed: $quiet_out"

silent_out="$(run_build --summary none)"
[ -z "$silent_out" ] || fail "'--summary none' printed: $silent_out"

help_out="$("$ZIG" build --help 2>&1)"
case "$help_out" in
    *"(Default) Only print failed steps"*)
        fail "'zig build --help' still calls 'failures' the default" ;;
esac
case "$help_out" in
    *"all"*"(default)"*) ;;
    *) fail "'zig build --help' does not mark 'all' as the default" ;;
esac

echo "build summary default: OK (default prints, failures/none silent, help names all)"
