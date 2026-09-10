#!/bin/bash
# run-all.sh -- z language test matrix (compile+run tests/*.zig + tests-fail/*.zig
# expected-reject group)
# Usage: run-all.sh [-jN] [keyword...]
#   [slim V86] home-grown backends removed, always LLVM.
#   -jN      parallel slots (default $ZIG_CO_JOBS or 16)
#   keyword  run only cases whose filename (basename) contains any keyword
# Parallel model: slot pool - N jobs run concurrently (compile+run each its own
# process); each finished job is immediately replaced, so one slow case never stalls
# the rest; verdicts are collected in case order after all jobs drain.
# Avoids blowing up CPU/OOM by opening everything at once while using cores to
# significantly speed the compile-heavy matrix (~1-3s stage3 compile per case).
# Env vars: ZIG_CO_Z compiler (default per mode)
#           ZIG_CO_ALLOW_STALE=1 admits stale compilers (binary older than sources
#             errors out by default - once wasted a whole round chasing 20 aborts of
#             false regression from a stale llvmgen in default mode)
#           ZIG_CO_TMP output dir (default $PROJ_ROOT/work/run - all products converge
#             into the project dir; /tmp no longer used: tmpfs is small and shared with
#             the system; filling it once caused wide silent false failures, and behavior
#             differs across machines)
#           ZIG_CO_CC_T compile timeout seconds (default 300); ZIG_CO_RUN_T run timeout
#           seconds (default 60)
#           ZIG_CO_JOBS parallel slots (default 16)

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

# -- Self-contained logging (work/log/ rules): callers never redirect manually --
# pid file for background polling: while kill -0 $(cat work/log/run-all-<tag>.pid);
# do sleep 15; done
lib_logging "run-all-llvm" "run-all-latest.log"

# [slim V86] home-grown backends removed, always LLVM (-fllvm equals default).
Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"

lib_staleness "results would falsely regress"

# Test cache isolation (full rationale in run-lib.sh lib_cache_env).
lib_cache_env
ZIG_CO_TEST_GC_BUDGET_M="${ZIG_CO_TEST_GC_BUDGET_M:-8192}"
gc_size=$(du -sm "$TEST_GCACHE" 2>/dev/null | cut -f1)
if [ "${gc_size:-0}" -gt "$ZIG_CO_TEST_GC_BUDGET_M" ]; then
    echo "=== cache clear: $TEST_GCACHE ${gc_size}M > ${ZIG_CO_TEST_GC_BUDGET_M}M, rebuild wholesale ==="
    rm -rf "$TEST_GCACHE"; mkdir -p "$TEST_GCACHE"
    printf '%s' "$Z_STAMP" > "$STAMP_FILE"
fi

# Link temp files likewise converge into the project (same rationale).
# V82-3d: link temp file TTL 6h too generous -> 2h; probe qd/ caches keep newest 2
# pairs.
find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
if [ -d "$TMPDIR/qd" ]; then
    # Keep newest 3 entries (in-flight probe caches/binaries), delete the rest -
    # one-shot products.
    find "$TMPDIR/qd" -maxdepth 1 -mindepth 1 -printf '%T@ %p\n' 2>/dev/null | \
        sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
fi

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run}"
mkdir -p "$OUT_DIR" 2>/dev/null || OUT_DIR="${TMPDIR:-/tmp}"
# V82-3d: zrun_* cleanup keeps "newest 3, delete rest" (was mtime+3 days: dir mtime
# refreshes on every write, continuous matrix runs stay forever fresh -> 67 dirs 61G
# bloat proven).
# Failure logs inside the newest 3 still reviewable; older verdicts double-archived by
# summary lines + log files.
find "$OUT_DIR" -maxdepth 1 -name 'zrun_*' -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf

# Disk pre-check: refuse to run with OUT_DIR free < 4G. Full disks once caused wide
# silent false failures (compile products/link temps nowhere to land, verdict lines
# lost) (V64 lesson).
avail_m=$(df -m "$OUT_DIR" 2>/dev/null | awk 'NR==2{print $4}')
if [ "${avail_m:-0}" -lt 4096 ]; then
    echo "ERROR: $OUT_DIR only ${avail_m}M free (need >= 4G). Clean up and retry, or point ZIG_CO_TMP= at a big disk." >&2
    exit 3
fi
# Per-instance work dirs (PID isolation): concurrent matrices never overwrite/erase
# each other's round outputs/binaries/logs (once lost 5 cases' verdict lines to shared
# _zjob files deleting each other).
RUN_DIR="$OUT_DIR/zrun_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

# Collect cases: "kind name file"
collect_cases() {
    local f name
    for f in "$PROJ_ROOT"/tests/*.zig; do
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "tests $name $f"
    done
    for f in "$PROJ_ROOT"/tests-fail/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "tests-fail $name $f"
    done
}

# Single-case verdict (logic identical to the original serial version)
# Output: "VERDICT  name[: detail]" to stdout
run_one() {
    local kind="$1" name="$2" f="$3" cl rl cc
    case "$kind" in
        tests)
            cl="$RUN_DIR/t_${name}.c.log"; rl="$RUN_DIR/t_${name}.r.log"
            # R2: @cImport tests need libc linkage (include path probing depends on -lc)
            local extra_args=()
            case "$name" in
                *cimport*) extra_args=(-lc) ;;
            esac
            if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" "${extra_args[@]}" -femit-bin="$RUN_DIR/t_$name" >"$cl" 2>&1; then
                if timeout "$RUN_T" "$RUN_DIR/t_$name" >"$rl" 2>&1; then
                    echo "PASS $name"
                else
                    echo "FAIL $name: run failed/timed out rc=$? $(tail -1 "$rl" | tr -d '\r')"
                fi
                # V82-3d: delete binaries right after pass/fail verdict (~8M/case) -
                # run logs already archive the verdict basis, reruns have compile cache
                # (seconds); otherwise 1.6G disk bloat per matrix round (67 zrun_ dirs 61G
                # proven).
                rm -f "$RUN_DIR/t_$name"
            else
                cc=$?
                if [ $cc -eq 124 ]; then
                    echo "FAIL $name: compile timeout(>${CC_T}s)"
                elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
                    echo "ABORT $name: compiler crash(SIGABRT/SIGSEGV) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')"
                else
                    echo "FAIL $name: compile failed rc=$cc $(grep -m1 'error:' "$cl" | tr -d '\r')"
                fi
            fi
            ;;
        tests-fail)
            cl="$RUN_DIR/tf_${name}.log"
            if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
                echo "FAIL $name(expect-fail): should have been rejected but compiled"
            else
                cc=$?
                if [ $cc -eq 124 ]; then
                    echo "FAIL $name(expect-fail): compile timeout"
                elif [ $cc -eq 134 ] || [ $cc -eq 139 ]; then
                    echo "ABORT $name(expect-fail): compiler crash (should reject gracefully) $(grep -m1 -E 'Aborted|Segmentation' "$cl" | tr -d '\r')"
                else
                    echo "PASS $name(expect-fail)"
                fi
            fi
            ;;
    esac
}

# verdict line -> count category
classify() {
    case "$1" in
        PASS*) echo pass ;;
        FAIL*) echo fail ;;
        ABORT*) echo abort ;;
        *) echo other ;;
    esac
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
[ "$total" -eq 0 ] && { echo "no cases matched"; exit 0; }
echo "=== matrix start: $total cases, $JOBS slot pool ==="

declare -A CNT=([pass]=0 [fail]=0 [abort]=0)
declare -a FAILED=()
declare -a ABORTED=()
record_list() {
    case "$1" in
        fail) FAILED+=("$2") ;;
        abort) ABORTED+=("$2") ;;
    esac
}
case_name() {
    local item=(${CASES[$1]})
    echo "${item[1]}"
}
GUARD_KIND=fail
GUARD_SUFFIX=" (OUT dir full or scheduler anomaly?)"
pool_run

echo ""
echo "work dir (logs): $RUN_DIR"

# Failed-case error details dumped directly: compile errors -> error: lines; run failures
# -> output tails; no per-case RUN_DIR digging (log bodies still fully kept in RUN_DIR).
show_detail() {
    local n="$1" base f
    base="${n%(expect-fail)}"; base="${base%(no-verdict)}"
    for f in "$RUN_DIR/t_${base}.c.log" "$RUN_DIR/tf_${base}.log"; do
        [ -f "$f" ] || continue
        if grep -q "error:" "$f" 2>/dev/null; then
            echo "  > $n - compile error (${f#$PROJ_ROOT/}) :"
            grep -m3 "error:" "$f" | sed 's/^/      /'
            return
        fi
    done
    f="$RUN_DIR/t_${base}.r.log"
    if [ -s "$f" ]; then
        echo "  > $n - run output tail (${f#$PROJ_ROOT/}) :"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  > $n - see $RUN_DIR/ for details"
    fi
}
if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
    echo "---- failure details ----"
    for n in "${FAILED[@]}"; do show_detail "$n"; done
    for n in "${ABORTED[@]}"; do
        base="${n%(expect-fail)}"
        echo "  > $n - compiler crash stack tail (t_${base}.c.log):"
        tail -5 "$RUN_DIR/t_${base}.c.log" 2>/dev/null | sed 's/^/      /'
    done
fi
[ ${#FAILED[@]} -gt 0 ] && echo "failed: ${FAILED[*]}"
[ ${#ABORTED[@]} -gt 0 ] && echo "abort_compiler: ${ABORTED[*]}"
echo "matrix log: $LOG_FILE"
echo "==== summary ===="
echo "pass=${CNT[pass]} fail=${CNT[fail]} tests-fail_abort=${CNT[abort]}"
# Explicit exit codes: 0=all green; 1=cases failed/compiler abort. (Scripts used to end
# on a trailing [ ] expression's value - false exactly when all green -> rc=1, once
# misread as "green but rc!=0".)
if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
    exit 1
fi
exit 0