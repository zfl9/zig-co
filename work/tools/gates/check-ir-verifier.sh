#!/bin/bash
# check-ir-verifier.sh -- the LLVM verifier stays in the pipeline, unconditionally.
#
# The liveness gate that used to check every body before codegen is retired (spec 5.4), and the
# replacement is this file's `assertions_on` flag: it adds `VerifierPass` to the pipeline on the way
# in and on the way out, which is the only thing that reads the finished IR before the backend
# does. Its failure shape is quiet in the worst way -- a ReleaseFast build compiles the flag out,
# the pass disappears, and every test still passes because the suite runs a Debug compiler. So the
# flag is checked as source shape rather than trusted: it must read `true`, sit outside every
# preprocessor conditional, and every `VerifierPass()` site must be gated by it.
#
# Why a source gate and not a test: there is no observable difference to assert on. The verifier's
# job is to reject broken IR, and a compiler that produces none has nothing to report either way;
# a program that made the verifier fire would be a bug, not a fixture. What can be asserted is that
# the two calls are still there and still unconditional, which is exactly what this checks.
#
# Usage: ./work/gates.sh invokes this; manual use:
#   ./work/tools/gates/check-ir-verifier.sh
#   ./work/tools/gates/check-ir-verifier.sh --file PATH   (the gate's own negative control)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

SOURCE="$PROJ_ROOT/src/zig_llvm.cpp"
if [ "${1:-}" = "--file" ]; then
    SOURCE="${2:-}"
    if [ -z "$SOURCE" ]; then
        echo "usage: $0 [--file PATH]" >&2
        exit 2
    fi
elif [ -n "${1:-}" ]; then
    echo "usage: $0 [--file PATH]" >&2
    exit 2
fi
if [ ! -s "$SOURCE" ]; then
    echo "ir verifier: FAIL -- no source at ${SOURCE#"$PROJ_ROOT"/}" >&2
    exit 2
fi

# Depth of the preprocessor conditionals, per line of interest. A conditional around the flag or
# around a verifier site is the failure this gate exists for, and NDEBUG is only one way to write
# it: `#if LLVM_ENABLE_ASSERTIONS`, an `#ifdef` around the whole function, all read the same here.
SCAN=$(awk '
    /^[[:space:]]*#[[:space:]]*(if|ifdef|ifndef)/ { depth++; next }
    /^[[:space:]]*#[[:space:]]*(else|elif)/       { next }
    /^[[:space:]]*#[[:space:]]*endif/            { if (depth > 0) depth--; next }
    /^static const bool assertions_on = true;[[:space:]]*$/ { print "def " NR " " depth ; defs++; next }
    /assertions_on[[:space:]]*=[[:space:]]*(false|0)/       { print "flipped " NR " " depth ; flipped++ ; next }
    /VerifierPass\(\)/                                      { print "site " NR " " depth ; sites++ ; next }
    /if[[:space:]]*\(assertions_on\)/                       { print "gate " NR " " depth ; gates++ ; next }
    /assertions_on/                                         { print "other " NR " " depth ; next }
    END {
        printf "counts %d %d %d %d\n", defs, flipped, sites, gates
        printf "depth_fail %d\n", depth
    }
' "$SOURCE")

defs=0; flipped=0; sites=0; gates=0
bad_depth=""
sites_ungated=""
while read -r kind line depth; do
    case "$kind" in
        def)   defs=$((defs + 1)); [ "$depth" -ne 0 ] && bad_depth="${bad_depth}flag@${line} " ;;
        site)  sites=$((sites + 1)); [ "$depth" -ne 0 ] && bad_depth="${bad_depth}verifier@${line} " ;;
        gate)  gates=$((gates + 1)); [ "$depth" -ne 0 ] && bad_depth="${bad_depth}gate@${line} " ;;
    esac
done <<< "$(grep -E '^(def|site|gate) ' <<< "$SCAN")"

# Each verifier site must be gated by the flag on the immediately preceding line; a site standing
# on its own is either a verifier nobody can turn off or (worse) a flag that a second site bypasses.
while read -r kind line _; do
    [ "$kind" = "site" ] || continue
    prev=$((line - 1))
    if ! grep -qE "^(def|gate) ${prev} " <<< "$SCAN"; then
        sites_ungated="${sites_ungated}${line} "
    fi
done <<< "$(grep -E '^site ' <<< "$SCAN")"

counts=$(grep -E '^counts ' <<< "$SCAN")
read -r _ defs flipped sites gates <<< "$counts"
depth_left=$(awk '/^depth_fail /{print $2}' <<< "$SCAN")

fail() { echo "ir verifier: FAIL -- $1" >&2; exit 1; }

# Floor: the scan found nothing at all, which means the file this gate keys on moved or was
# renamed. Silence must not read as success.
[ "$defs" -eq 0 ] && [ "$sites" -eq 0 ] && \
    fail "no 'assertions_on' and no 'VerifierPass()' in ${SOURCE#"$PROJ_ROOT"/}: the gate keys on both names"
[ "$flipped" -ne 0 ] && \
    fail "the flag is set to false somewhere: both verifier sites then compile into nothing, silently"
[ "$defs" -ne 1 ] && \
    fail "expected one 'static const bool assertions_on = true;' definition, found ${defs}: the flag was renamed or duplicated (${SOURCE#"$PROJ_ROOT"/})"
[ -n "$bad_depth" ] && \
    fail "inside a preprocessor conditional: ${bad_depth}(a release build drops whatever it wraps)"
[ "$sites" -lt 2 ] && \
    fail "expected the verifier on the way in and on the way out (2 'VerifierPass()' sites), found ${sites}"
[ "$sites" -ne "$gates" ] && \
    fail "${sites} 'VerifierPass()' site(s) but ${gates} 'if (assertions_on)' gate(s): one site is ungated"
[ -n "$sites_ungated" ] && \
    fail "site(s) ${sites_ungated}are not gated by 'if (assertions_on)' on the preceding line"
if [ "$depth_left" -ne 0 ]; then
    fail "${depth_left} unterminated preprocessor conditional(s) in ${SOURCE#"$PROJ_ROOT"/}: the depth scan cannot be trusted"
fi

echo "ir verifier: OK  flag=unconditional verifier_sites=${sites}"
