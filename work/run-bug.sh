#!/bin/bash
# run-bug.sh -- tests-bug/ booked-bug matrix (replicates run-probe.sh four-state
# verdicts)
# Usage: run-bug.sh [-jN] [keyword...]
#   -jN      parallel slots (default $ZIG_CO_JOBS or 16, aligned with run-all.sh)
#   keyword  run only bug cases whose filename (basename) contains any keyword
# Four verdict states (same semantics as run-probe.sh):
#   PASS    compile+run success (asserts inside files) - bug fixed, promotable to
#           tests/
#   REJECT  graceful compile-time rejection - still a bug if the bug expects pass
#           (over-strict guard)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - still booked
#   RUNFAIL compile ok but run failed/timed out/assertion failed (wrong values) -
#           still booked
# Env vars: same as run-all.sh (ZIG_CO_Z / ZIG_CO_ALLOW_STALE / ZIG_CO_TMP /
#           ZIG_CO_CC_T / ZIG_CO_RUN_T / ZIG_CO_JOBS), sharing the cache isolation
#           system.

ARGS=()
JOBS="${ZIG_CO_JOBS:-16}"
for a in "$@"; do
    case "$a" in
        -j[0-9]*) JOBS="${a#-j}" ;;
        *) ARGS+=("$a") ;;
    esac
done
FILTER_ARGS=("${ARGS[@]}")
match_name() {
    local name="$1" kw
    [ ${#FILTER_ARGS[@]} -eq 0 ] && return 0
    for kw in "${FILTER_ARGS[@]}"; do
        case "$name" in
            *"$kw"*) return 0 ;;
        esac
    done
    return 1
}
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"
. "$SCRIPT_DIR/run-lib.sh"

lib_logging "run-bug" "run-bug-latest.log"

Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
lib_staleness "bug verdicts untrusted"

# Cache isolation: see run-lib.sh lib_cache_env.
lib_cache_env

export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run/bug}"
mkdir -p "$OUT_DIR" || OUT_DIR="${TMPDIR:-$PROJ_ROOT/work/tmp}"
find "$OUT_DIR" -maxdepth 1 -name 'zb_*' -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
RUN_DIR="$OUT_DIR/zb_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

collect_cases() {
    local f name
    for f in "$PROJ_ROOT"/tests-bug/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "$name $f"
    done
}

# CRASH false-positive guard (2026-09-06): with --verbose-air, .c.log holds full AIR
# dumps whose error-set names OperationAborted / panic strings / unreach instructions
# trip bare-keyword grep. Filter AIR dump lines first (section marks + %number-led
# instruction lines), then match in diagnostic context. Isomorphic with run-probe.sh
# (both scripts judge identically). True error lines anchor at file:line:col (normal
# zig diagnostics always this shape, never in AIR dumps).
crash_hint() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null | grep -qiE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable'
}
crash_hint_line() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null | grep -m1 -iE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable' | tr -d '\r'
}
first_error_line() {
    local f="$1"
    grep -m1 -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | tr -d '\r'
}

# Single-case four-state verdict (isomorphic with run-probe.sh run_one)
run_one() {
    local name="$1" f="$2" cl rl cc
    cl="$RUN_DIR/x_${name}.c.log"; rl="$RUN_DIR/x_${name}.r.log"
    if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" -femit-bin="$RUN_DIR/x_$name" >"$cl" 2>&1; then
        if timeout "$RUN_T" "$RUN_DIR/x_$name" >"$rl" 2>&1; then
            echo "PASS $name"
        else
            rc=$?
            if [ $rc -eq 124 ]; then
                echo "RUNFAIL $name: run timeout(>${RUN_T}s)"
            else
                echo "RUNFAIL $name: run failed rc=$rc $(tail -1 "$rl" | tr -d '\r')"
            fi
        fi
        rm -f "$RUN_DIR/x_$name"
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            echo "TIMEOUT $name: compile timeout(>${CC_T}s)"
        elif [ $cc -eq 134 ] || [ $cc -eq 139 ] || crash_hint "$cl"; then
            echo "CRASH $name: compiler crash rc=$cc $(crash_hint_line "$cl")"
        else
            echo "REJECT $name: compile-time rejection $(first_error_line "$cl")"
        fi
    fi
}

classify() {
    case "$1" in
        PASS*) echo pass ;;
        REJECT*) echo reject ;;
        CRASH*) echo crash ;;
        RUNFAIL*|TIMEOUT*) echo runfail ;;
        *) echo other ;;
    esac
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
[ "$total" -eq 0 ] && { echo "no cases matched (tests-bug/ empty?)"; exit 0; }
echo "=== booked-bug matrix start: $total cases, $JOBS slot pool ==="

declare -A CNT=([pass]=0 [reject]=0 [crash]=0 [runfail]=0)
declare -a REJECTED=() CRASHED=() RUNFAILED=()
record_list() {
    case "$1" in
        reject) REJECTED+=("$2") ;;
        crash) CRASHED+=("$2") ;;
        runfail) RUNFAILED+=("$2") ;;
    esac
}
case_name() {
    local item=(${CASES[$1]})
    echo "${item[0]}"
}
GUARD_KIND=runfail
GUARD_SUFFIX=""
pool_run

echo ""

show_detail() {
    local n="$1" base="$1" f
    f="$RUN_DIR/x_${base}.c.log"
    if first_error_line "$f" | grep -q .; then
        echo "  > $n - compile error lines:"
        grep -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | head -3 | sed 's/^/      /'
        return
    fi
    if crash_hint "$f"; then
        echo "  > $n - compiler crash stack tail:"
        tail -6 "$f" | sed 's/^/      /'
        return
    fi
    f="$RUN_DIR/x_${base}.r.log"
    if [ -s "$f" ]; then
        echo "  > $n - run output tail:"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  > $n - see $RUN_DIR/ for details"
    fi
}
if [ ${#REJECTED[@]} -gt 0 ] || [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
    echo "---- non-PASS details ----"
    for n in "${REJECTED[@]}"; do show_detail "$n"; done
    for n in "${CRASHED[@]}"; do show_detail "$n"; done
    for n in "${RUNFAILED[@]}"; do show_detail "$n"; done
    echo "reject: ${REJECTED[*]}"
    echo "crash: ${CRASHED[*]}"
    echo "runfail: ${RUNFAILED[*]}"
fi
echo "bug matrix log: $LOG_FILE"
echo "==== booked-bug summary ===="
echo "pass=${CNT[pass]} reject=${CNT[reject]} crash=${CNT[crash]} runfail=${CNT[runfail]} (total=$total)"
if [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
    exit 1
fi
exit 0