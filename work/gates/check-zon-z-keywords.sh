#!/bin/bash
# check-zon-z-keywords.sh -- verify ZON rejects z keywords with diagnostics instead of crashing.
#
# The fixtures under testdata/ must produce: ordinary exits 0; zcall and zfn exit nonzero with
# their message and no panic. The fixture directory is an argument so mutation sweeps can point at a
# modified copy. Usage: check-zon-z-keywords.sh [-v] [testdata-dir]

set -u
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
TESTDATA="$SCRIPT_DIR/testdata"
ZIG="$PROJ_ROOT/zig"

VERBOSE=no
case "${1:-}" in
    -v|--verbose) VERBOSE=yes; shift ;;
esac
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ ! -d "$1" ]; }; then
    echo "usage: $0 [-v] [testdata-dir]" >&2
    exit 2
fi
[ "$#" -eq 1 ] && TESTDATA="$1"

if [ ! -x "$ZIG" ]; then
    echo "zon z keywords: FAIL -- no compiler at ${ZIG#"$PROJ_ROOT"/}; run ./work/build.sh first" >&2
    exit 1
fi

# Fixtures are the whole input of this gate, so their absence is a failure rather than an empty run.
for fixture in zon-ordinary.zon zon-z-call.zon zon-z-fn.zon; do
    if [ ! -s "$TESTDATA/$fixture" ]; then
        echo "zon z keywords: FAIL -- missing or empty fixture ${TESTDATA#"$PROJ_ROOT"/}/$fixture" >&2
        exit 1
    fi
done

failures=0
# run_fixture <file> <expectation> [message]
#   expectation = pass        -> exit 0, no output required
#   expectation = reject:<m>  -> non-zero exit, output contains <m>, no panic
run_fixture() {
    local file="$1" expectation="$2" output status
    output="$("$ZIG" fmt --ast-check "$TESTDATA/$file" 2>&1)"
    status=$?
    if [ "$VERBOSE" = yes ]; then
        echo "--- $file (exit $status)"
        printf '%s\n' "$output" | sed 's/^/    /'
    fi
    case "$expectation" in
        pass)
            if [ "$status" -ne 0 ]; then
                echo "FAIL  $file: the positive control must pass, exit $status"
                printf '%s\n' "$output" | sed 's/^/      /'
                failures=$((failures + 1))
            fi
            ;;
        reject:*)
            local expected="${expectation#reject:}"
            if [ "$status" -eq 0 ]; then
                echo "FAIL  $file: expected a refusal, exit 0"
                failures=$((failures + 1))
            elif printf '%s' "$output" | grep -q "panic:"; then
                echo "FAIL  $file: the reader panicked instead of reporting (exit $status)"
                printf '%s\n' "$output" | head -4 | sed 's/^/      /'
                failures=$((failures + 1))
            elif ! printf '%s' "$output" | grep -qF -- "$expected"; then
                echo "FAIL  $file: refused, but not with the expected message"
                echo "      expected: $expected"
                printf '%s\n' "$output" | head -4 | sed 's/^/      /'
                failures=$((failures + 1))
            fi
            ;;
    esac
}

run_fixture zon-ordinary.zon pass
run_fixture zon-z-call.zon "reject:keyword 'zcall' is not allowed in ZON"
# `zfn` rides the shared function-type arm; the wording is upstream's, so the anchor is the part a
# zfn-specific arm would have to keep if it replaced the shared one.
run_fixture zon-z-fn.zon "reject:types are not available in ZON"

if [ "$failures" -ne 0 ]; then
    echo "zon z keywords: FAIL  fixture(s) with problems=$failures" >&2
    exit 1
fi
echo "zon z keywords: OK  fixtures=3 refusals=2 panics=0"
