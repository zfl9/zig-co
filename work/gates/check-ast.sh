#!/bin/bash
# check-ast.sh -- parse every Zig source the build and its source tools compile.
#
# ast-check is syntax only: type errors still surface from the build. It is still worth a
# separate verdict because a syntax error in an unbuilt branch otherwise costs a whole build
# before it is reported. The set is the compiler sources, the build script and the source-index
# bridge; tests-reject/ is excluded because some of its cases are deliberately unparsable.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

ZIG="$(zig_co_zig)"
if [ ! -x "$ZIG" ]; then
    echo "ast: FAIL -- no compiler at $ZIG; run ./work/build.sh first"
    exit 1
fi

# Same pool rule as gates.sh: a quarter of the cores, 2 to 4. ast-check starts a process per
# file, so a wider pool spends more on startup than on parsing.
jobs=$(( $(nproc 2>/dev/null || echo 4) / 4 ))
[ "$jobs" -lt 2 ] && jobs=2
[ "$jobs" -gt 4 ] && jobs=4

shopt -s globstar nullglob
mapfile -t files < <(
    printf '%s\n' \
        "$PROJ_ROOT/build.zig" \
        "$PROJ_ROOT"/src/**/*.zig \
        "$PROJ_ROOT"/lib/std/zig/**/*.zig \
        "$PROJ_ROOT"/work/source-ast/*.zig | LC_ALL=C sort -u
)
if [ "${#files[@]}" -eq 0 ]; then
    echo "ast: FAIL -- no Zig sources matched the check set"
    exit 2
fi

printf '%s\0' "${files[@]}" | xargs -0 -r -P "$jobs" -n1 "$ZIG" ast-check
printf 'ast OK: %d files\n' "${#files[@]}"
