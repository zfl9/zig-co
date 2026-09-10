#!/bin/bash
# run-probe.sh -- tests-probe/ probe matrix (triage stage only)
# Usage: run-probe.sh [-jN] [keyword...]
#   -jN      parallel slots (default $ZIG_CO_JOBS or 16, aligned with run-all.sh)
#   keyword  run only probes whose filename (basename) contains any keyword
# Four verdict states (probe staging only; REJECT/CRASH split beyond run-all):
#   PASS    compile+run success (asserts live inside probe files: wrong values mean
#           rc!=0)
#   REJECT  graceful compile-time rejection - "over-strict guard" suspect: qualifying
#           probes should run clean; if semantics truly demand rejection, hand-triage to
#           tests-fail/ (with // error: notes)
#   CRASH   compiler crash (SIGABRT/SIGSEGV/panic) - iron proof of a new bug, to
#           tests-bug/
#   RUNFAIL compile ok but run failed/timed out/assertion failed - wrong values or
#           runtime crash suspect; human verdict: wrong values to tests-bug/, env
#           issues fix the probe
# Triage discipline in docs/conventions.md section 3: probe four-state triage, promoted
# to tests/ only on formal pass.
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

# -- Self-contained logging (same as run-all.sh): live terminal + work/log/ archive --
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/run-probe-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/run-probe.pid"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LOG_DIR/run-probe-latest.log"
exec > >(tee "$LOG_FILE") 2>&1
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"
# Staleness check (same as run-all: probes eat compiler behavior, stale binaries mean
# false triage)
if [ -z "${ZIG_CO_Z:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    stale=$(find "$PROJ_ROOT/work/zig-src/src" \
                 "$PROJ_ROOT/work/zig-src/lib/std/zig" \
                 -name '*.zig' -newer "$Z_BASE" -print -quit 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "ERROR: compiler $Z_BASE older than newest sources (e.g. ${stale#$PROJ_ROOT/}), probe results untrusted." >&2
        echo "  rebuild first: ./work/build-fast.sh ; or ZIG_CO_ALLOW_STALE=1 to admit explicitly." >&2
        exit 2
    fi
fi
Z="${ZIG_CO_Z:-$Z_BASE}"

# -- Cache isolation (same system as run-all.sh: version-stamp guard auto-clears, never
# lands in ~/.cache) --
# 2026-09-06: stamp hardened from mtime:size to sha256 (same content different mtime
# always hits; same mtime different content (e.g. git ops / clock skew) always clears -
# mtime:size has false-hit missed clears).
TEST_CACHE="$PROJ_ROOT/.zig-cache"
TEST_GCACHE="$PROJ_ROOT/.zig-global-cache"
z_stamp="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
stamp_file="$TEST_GCACHE/.stamp"
old_stamp=$(cat "$stamp_file" 2>/dev/null || echo none)
if [ "$old_stamp" != "$z_stamp" ]; then
    echo "=== cache isolation: compiler changed, clearing test caches ==="
    rm -rf "$TEST_CACHE" "$TEST_GCACHE"
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
printf '%s' "$z_stamp" > "$stamp_file"
# ZIG_CO_ZFLAGS: passthrough extra zig compile flags (e.g. --verbose-llvm-ir), same
# cache isolation / timeout / logging system. Note: --verbose-air/--debug-log need
# enable_debug_extensions, silently no output on stage3 (dev=llvm_only slimmed) -
# AIR forensics go through ZIG_CO_ZFLAGS="--debug-log z_lower" (log.debug always
# available).
# shellcheck disable=SC2206
ZFLAGS=(${ZIG_CO_ZFLAGS:-})
CACHE_ARGS=(--cache-dir "$TEST_CACHE" --global-cache-dir "$TEST_GCACHE")

export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run/probe}"
mkdir -p "$OUT_DIR" || OUT_DIR="${TMPDIR:-$PROJ_ROOT/work/tmp}"
# V82-3d: zprobe_* cleanup - keep newest 3, delete rest (same policy as run-all).
find "$OUT_DIR" -maxdepth 1 -name 'zprobe_*' -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
RUN_DIR="$OUT_DIR/zprobe_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

collect_cases() {
    local f name
    for f in "$PROJ_ROOT"/tests-probe/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "$name $f"
    done
}

# CRASH false-positive guard (2026-09-06): with --verbose-air, .c.log holds full AIR
# dumps whose error-set names OperationAborted / panic strings / unreach instructions
# trip bare-keyword grep. Filter AIR dump lines first (section marks + %number-led
# instruction lines), then match in diagnostic context. True error lines anchor at
# file:line:col (normal zig diagnostics always this shape, never in AIR dumps).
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

# Single-probe four-state verdict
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
        # V82-3d: delete binaries right after verdict (one-shot probe products, logs archive
        # the verdict basis).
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
[ "$total" -eq 0 ] && { echo "no cases matched (tests-probe/ empty?)"; exit 0; }
echo "=== probe matrix start: $total cases, $JOBS slot pool ==="

declare -A CNT=([pass]=0 [reject]=0 [crash]=0 [runfail]=0)
declare -a REJECTED=() CRASHED=() RUNFAILED=()
declare -a OUTFILES=()
idx=0; running=0
launch_one() {
    local item out
    item=(${CASES[$idx]})
    out="$RUN_DIR/_zjob_c${idx}.out"
    OUTFILES[$idx]="$out"
    (run_one "${item[0]}" "${item[1]}" > "$out" 2>&1) &
    idx=$((idx+1)); running=$((running+1))
}
# Slot pool: fill all slots, then replace each finished job immediately (wait -n),
# so one slow case no longer stalls the rest (replaces the old round barrier).
while [ "$idx" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; do
    launch_one
done
while [ "$running" -gt 0 ]; do
    wait -n
    running=$((running-1))
    while [ "$idx" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; do
        launch_one
    done
done
# Collect verdicts in case order (per-case OUT files persist until read, as before).
for i in $(seq 0 $((total-1))); do
    item=(${CASES[$i]})
    got=0
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        got=1
        kind=$(classify "$line")
        CNT[$kind]=$((CNT[$kind]+1))
        name=$(echo "$line" | awk '{print $2}')
        name="${name%:}"
        case "$kind" in
            reject) REJECTED+=("$name") ;;
            crash) CRASHED+=("$name") ;;
            runfail) RUNFAILED+=("$name") ;;
        esac
        echo "$line"
    done < "${OUTFILES[$i]}"
    if [ "$got" -eq 0 ]; then
        CNT[runfail]=$((CNT[runfail]+1))
        jname="${item[1]}"
        RUNFAILED+=("$jname(no-verdict)")
        echo "RUNFAIL $jname: job produced no verdict"
    fi
    rm -f "${OUTFILES[$i]}"
done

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
echo "probe log: $LOG_FILE"
echo "==== probe summary ===="
echo "pass=${CNT[pass]} reject=${CNT[reject]} crash=${CNT[crash]} runfail=${CNT[runfail]} (total=$total)"
if [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
    exit 1
fi
exit 0