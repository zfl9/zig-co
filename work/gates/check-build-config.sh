#!/bin/bash
# Gate: the fork's build-system stance, checked where a regression is still cheap to see.
#
# Usage: ./work/gates/check-build-config.sh [--build-dir PATH]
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
#  2. the configured tree builds stage3 with the slimmed environment -- `build/stage3.args` is
#     cmake's projection of the options, and both build paths now configure before reading it, so
#     a red here means the source (CMakeLists.txt or the cmake argv in work/build.sh) produces
#     these arguments, not that a stale configure survived;
#  3. the default itself lives in `build.zig` and `CMakeLists.txt` only carries an explicit
#     override -- otherwise the two would declare the same fact twice, and a configure from an
#     older cache could produce the right args while the tree looks correct;
#  4. the configured stage3 carries the two dev options, `-Dlog` and `-Ddebug-extensions`. Both
#     default to `optimize == .Debug` in `build.zig`, so any other optimize mode loses them
#     silently: `--debug-log` would parse and print nothing, and the crash report and segfault
#     handler would be gone, which is exactly the diagnostics this tree's build mode exists for.
#     They are requested by name (`-DZIG_STAGE3_DEV_DIAGNOSTICS=on`, which `work/build.sh` passes)
#     rather than implied by the optimize override, so a release build through the same path stays
#     a release build;
#  5. the configured stage3 does not select an unsafe optimize mode. ReleaseFast and ReleaseSmall
#     turn the compiler's own `unreachable` into undefined behavior (a panic becomes a silent
#     SIGSEGV) and strip the symbols a backtrace needs. Debug and ReleaseSafe are the two that
#     keep the diagnostics, and ReleaseSafe is the documented default;
#  6. the source fingerprint has one implementation, in `build.zig`, and no producer of this tree
#     passes one: a script-computed fingerprint would be a second definition, and the value it
#     freezes at configure time disagrees with the tree as soon as a source file changes;
#  7. a request for a compiled-out backend is refused as an error. `-ofmt=c` is a documented CLI
#     request, and the compiled-out backend is a property of the configured environment: without
#     the refusal it reaches that backend's `dev.check` and aborts the process, which is
#     indistinguishable from a compiler bug on the user's side.
#
# `--build-dir` exists so the checks can be pointed at mutated copies: a check whose failing
# shape has never been seen is a check nobody can trust.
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

# 2. The configured tree builds stage3 in the slimmed environment. The default comes from
# build.zig, so the argument may be absent; what must not happen is an override to something else.
if [ -f "$BUILD_DIR/build/stage3.args" ]; then
    dev_arg=$(grep -- '^-Ddev=' "$BUILD_DIR/build/stage3.args" || true)
    case "$dev_arg" in
        "" | -Ddev=llvm_only) ;;
        *) fail "build/stage3.args sets '$dev_arg'; stage3 would be built with a different backend set than this repository tests" ;;
    esac
    # 4. The dev options that do not follow a non-Debug optimize mode.
    for dev_option in -Dlog -Ddebug-extensions; do
        if grep -qx -- "$dev_option" "$BUILD_DIR/build/stage3.args"; then
            :
        else
            fail "build/stage3.args is missing $dev_option; the configured stage3 would drop --debug-log or the crash diagnostics"
        fi
    done
    # 5. No optimize mode whose panics are undefined behavior.
    while read -r arg; do
        case "$arg" in
            -Doptimize=ReleaseFast | -Doptimize=ReleaseSmall)
                fail "build/stage3.args selects $arg; that mode turns the compiler's own panics into silent SIGSEGVs and strips the backtrace symbols"
                ;;
        esac
    done <"$BUILD_DIR/build/stage3.args"
fi

# 3. The default lives in build.zig; CMakeLists.txt may only carry an explicit override.
if grep -q 'else .llvm_only' "$BUILD_DIR/build.zig"; then
    :
else
    fail "build.zig no longer defaults the dev environment to llvm_only"
fi
if grep -q 'set(ZIG_STAGE3_DEV_ENV ""' "$BUILD_DIR/CMakeLists.txt" \
    && grep -q 'if(NOT "${ZIG_STAGE3_DEV_ENV}" STREQUAL "")' "$BUILD_DIR/CMakeLists.txt"; then
    :
else
    fail "CMakeLists.txt no longer leaves the stage3 dev environment to build.zig (it must default to empty and pass the argument only when overridden)"
fi
# The knob that carries the request (check 4 reads the result; this one catches the source losing
# it, which a stale configure would hide). It stays a request, not a consequence of the optimize
# override: a ReleaseFast/Small stage3 built through this file does not inherit the dev options.
if grep -q 'if(ZIG_STAGE3_DEV_DIAGNOSTICS)' "$BUILD_DIR/CMakeLists.txt" \
    && grep -q 'ZIG_BUILD_ARGS -Dlog -Ddebug-extensions' "$BUILD_DIR/CMakeLists.txt"; then
    :
else
    fail "CMakeLists.txt no longer turns ZIG_STAGE3_DEV_DIAGNOSTICS into -Dlog -Ddebug-extensions"
fi

# 6. One implementation of the source fingerprint, owned by build.zig.
if grep -q '^fn sourceFingerprint' "$BUILD_DIR/build.zig" \
    && grep -q 'print-source-stamp' "$BUILD_DIR/build.zig"; then
    :
else
    fail "build.zig no longer owns the source fingerprint (sourceFingerprint / -Dprint-source-stamp)"
fi
if grep -q 'ZIG_STAGE3_VERSION' "$BUILD_DIR/CMakeLists.txt"; then
    fail "CMakeLists.txt configures a version metadata again; build.zig derives it from the tree for every producer"
fi
if [ -f "$BUILD_DIR/build/stage3.args" ] && grep -q -- '-Dversion-metadata\|-Dversion-string' "$BUILD_DIR/build/stage3.args"; then
    fail "build/stage3.args pins the version; the fingerprint must come from the tree at build time"
fi

# 7. The compiled-out C backend is refused as an error, not reached as an abort.
scratch="$(zig_co_scratch_dir gate-build-config)"
printf 'export fn f() void {}\n' >"$scratch/probe.zig"
probe_rc=0
probe_out=$(cd "$scratch" && ZIG_LOCAL_CACHE_DIR="$scratch/cache" ZIG_GLOBAL_CACHE_DIR="$scratch/cache-global" \
    "$ZIG_BIN" build-lib probe.zig -ofmt=c -femit-bin=probe.c 2>&1) || probe_rc=$?
case "$probe_rc" in
    1)
        if printf '%s\n' "$probe_out" | grep -q 'C backend is not compiled into this build'; then
            :
        else
            fail "-ofmt=c exited 1 without the C-backend message; got: $(printf '%s\n' "$probe_out" | head -1)"
        fi
        ;;
    *)
        fail "-ofmt=c exited $probe_rc (a crash, not a refusal); got: $(printf '%s\n' "$probe_out" | head -1)"
        ;;
esac

if [ "$failures" -ne 0 ]; then
    echo "build config: FAIL ($failures problem(s))" >&2
    exit 1
fi
echo "build config: OK  stage3_dev=llvm_only mismatch=rejected dev_options=paired safe_mode=checked fingerprint=build_zig c_backend=refused"
