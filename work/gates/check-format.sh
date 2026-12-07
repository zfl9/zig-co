#!/bin/bash
# check-format.sh -- check formatting with the compiler this tree built.
#
# A stock formatter does not know zcall/zfn/zfor and strips the quotes from @"zcall", leaving
# source this fork cannot parse; formatting has exactly one judge. The set is everything the build
# compiles from source, `lib/std/` included because the fork owns a file there (`co.zig`), plus the
# fork corpora. tests-reject/ is out of scope: some cases there are intentionally unparsable and
# must be rejected by the compiler, not by the formatter.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

ZIG="$(zig_co_zig)"
if [ ! -x "$ZIG" ]; then
    echo "format: FAIL -- no compiler at $ZIG; run ./work/build.sh first"
    exit 1
fi

shopt -s globstar nullglob
files=(
    "$PROJ_ROOT/build.zig"
    "$PROJ_ROOT"/src/**/*.zig
    "$PROJ_ROOT"/lib/std/**/*.zig
    "$PROJ_ROOT"/work/source-ast/*.zig
    "$PROJ_ROOT"/tests/*.zig
    "$PROJ_ROOT"/tests-probe/**/*.zig
    "$PROJ_ROOT"/tests-bug/*.zig
)
if [ "${#files[@]}" -eq 0 ]; then
    echo "format: FAIL -- no Zig sources matched the check set"
    exit 2
fi

"$ZIG" fmt --check "${files[@]}"
printf 'format OK: %d files\n' "${#files[@]}"
