#!/bin/bash
# check-zon-z-keywords.sh -- the z keywords are refused by the ZON reader, not crashed on.
#
# `zcall` and `zfn` are Zig keywords, so the tokenizer hands them to the ZON parser like any
# other. `parseZon` does not enforce its own subset ("TODO: set a flag in Parse struct" upstream),
# which means the nodes reach `ZonGen` and only that file decides what a .zon reader does with
# them. It used to decide `unreachable` for `zcall`: `zig fmt --ast-check` on a hand-written .zon
# carrying one panicked the compiler (exit 134). A keyword that turns a malformed data file into a
# crash is the one outcome a compiler must not have, and `fn_proto`'s "types are not available in
# ZON" arm is the shape to follow -- `zfn` already lands there, since the parser routes the
# keyword through `fn_proto`.
#
# Nothing else notices: the reject suite compiles .zig files, so no case can carry a .zon, and the
# ZIR/AIR gates never read one. Without this gate the fix is one `unreachable` away from being
# undone with every other check still green.
#
# Shape: fixtures under work/gates/testdata/. The ordinary one is the positive control -- it must
# pass with exit 0, so a reader that refuses everything cannot make the two negative checks vacuous.
# Each negative fixture must exit non-zero, print its own message, and print no panic.
#
# The fixture directory is an argument, because the teeth sweep doctors a fixture and must not edit
# this tree's own copy while a sibling gate may be reading it.
#
# Usage: ./work/gates.sh invokes this; manual use:
#   ./work/gates/check-zon-z-keywords.sh [-v] [testdata-dir]
# `grep -q` is the status this gate reads from a printf pipeline, so pipefail must stay off:
# an early match can close the pipe before the producer finishes and turn a green match into 141.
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
