#!/usr/bin/env bash
# Gate: the fork's build-system stance, checked where a regression is still cheap to see.
#
# Usage: ./work/tools/gates/check-build-config.sh [--build-dir PATH]
#
# The build-system delta is where three decisions live, and none of them has a user-visible
# symptom when it regresses: a stage3 built with every backend compiles and passes the whole
# suite exactly like the slimmed one, and the mismatched option pair (`-Ddev=llvm_only` with
# `-Denable-llvm=false`) only shows up in a hand invocation, as a compiler whose translate-c
# fails at runtime. So each fact is checked where it can still fail:
#
#  1. the mismatched pair is rejected -- provable by running it: the tree's own build script
#     evaluates its options before doing anything, so `zig build --help` with the pair exits 1
#     and names both flags;
#  2. the configured tree pins stage3 to `llvm_only` -- `build/stage3.args` is written at
#     configure time and read back verbatim by the incremental path, so a configured tree that
#     says anything else would build a different compiler than the one this repository tests;
#  3. `CMakeLists.txt` still declares that setting -- otherwise a configure from an older cache
#     could produce the same wrong args while the tree looks correct.
#
# `--build-dir` exists so the three checks can be pointed at mutated copies: a check whose
# failing shape has never been seen is a check nobody can trust.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
BUILD_DIR="$PROJ_ROOT"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --build-dir)
            shift
            BUILD_DIR="${1:-}"
            if [ -z "$BUILD_DIR" ]; then
                echo "usage: $0 [--build-dir PATH]" >&2
                exit 2
            fi
            ;;
        *) echo "usage: $0 [--build-dir PATH]" >&2; exit 2 ;;
    esac
    shift
done

if [ ! -f "$BUILD_DIR/build.zig" ]; then
    echo "build config: $BUILD_DIR has no build.zig" >&2
    exit 2
fi

failures=0
fail() {
    echo "build config: FAIL -- $1" >&2
    failures=$((failures + 1))
}

# The compiler that evaluates the build script must be the fork's own: `zcall` is a keyword here
# (lib/std/zig/tokenizer.zig) while the stock 0.15.2 tokenizer reads it as an identifier, so the
# two disagree about what the tree says. Nothing in this check is about formatting, but the same
# token rules decide whether build.zig parses at all, and a stock compiler would be testing stock
# semantics against a fork's build script.
ZIG_BIN="${ZIG_BIN:-$PROJ_ROOT/zig}"
if [ ! -x "$ZIG_BIN" ]; then
    echo "build config: cannot run -- no fork compiler at $ZIG_BIN (build it with ./work/build.sh)" >&2
    exit 2
fi

# The build script has to evaluate at all before any of the assertions below mean anything: an
# unreadable tree would otherwise make the mismatch check "pass" because everything fails.
help_out=$(cd "$BUILD_DIR" && "$ZIG_BIN" build --help 2>&1) || {
    fail "the build script does not evaluate (zig build --help failed)"
    printf '%s\n' "$help_out" | head -5 >&2
}
if printf '%s\n' "$help_out" | grep -q 'llvm_only'; then
    :
else
    fail "-Ddev does not list llvm_only, so the pair below cannot be formed"
fi

# 1. The mismatched pair is refused, and refused by the named check rather than by option
# parsing: the message has to mention both flags.
mismatch_rc=0
mismatch_out=$(cd "$BUILD_DIR" && "$ZIG_BIN" build --help -Ddev=llvm_only -Denable-llvm=false 2>&1) || mismatch_rc=$?
if [ "$mismatch_rc" -eq 0 ]; then
    fail "-Ddev=llvm_only -Denable-llvm=false was accepted (exit 0); it builds a compiler whose translate-c fails at runtime"
elif ! printf '%s\n' "$mismatch_out" | grep -q -- '-Ddev=llvm_only'; then
    fail "the pair failed (exit $mismatch_rc) but not with the named error; got: $(printf '%s\n' "$mismatch_out" | head -1)"
fi

# 2. The configured tree pins stage3 to the slimmed environment.
if [ -f "$BUILD_DIR/build/stage3.args" ]; then
    if grep -qx -- '-Ddev=llvm_only' "$BUILD_DIR/build/stage3.args"; then
        :
    else
        fail "build/stage3.args does not pin -Ddev=llvm_only; stage3 would be built with the wrong backend set"
    fi
fi

# 3. The declaration the configure step reads is still there.
if grep -q 'set(ZIG_STAGE3_DEV_ENV "llvm_only"' "$BUILD_DIR/CMakeLists.txt"; then
    :
else
    fail "CMakeLists.txt no longer defaults ZIG_STAGE3_DEV_ENV to llvm_only"
fi
if grep -q 'ZIG_BUILD_ARGS -Ddev=${ZIG_STAGE3_DEV_ENV}' "$BUILD_DIR/CMakeLists.txt"; then
    :
else
    fail "CMakeLists.txt no longer passes ZIG_STAGE3_DEV_ENV into ZIG_BUILD_ARGS"
fi

if [ "$failures" -ne 0 ]; then
    echo "build config: FAIL ($failures problem(s))" >&2
    exit 1
fi
echo "build config: OK  stage3_dev=llvm_only mismatch=rejected"
