#!/bin/bash
# run.sh -- shared test-matrix engine (invoked by the run-<suite>.sh wrappers).
#
# Suite identity comes from environment variables:
#   ZIG_CO_SUITE_DIR   case directory (tests, tests-reject, tests-probe, tests-bug)
#   ZIG_CO_SUITE_MODE  forward (compile and run clean) or reverse (expect compile rejection)
#   ZIG_CO_SUITE_PLAN  optional TSV: case -> unit_path -> unit -> run_arg; absent means one file
#                      per unit
#
# Verdicts: PASS, REJECT, COMPILED (reverse mode saw a compile success), RUNFAIL, TIMEOUT, CRASH.
# The summary line counts every bucket and asserts their sum equals total. Results and evidence go
# to work/log/run-<short>-<stamp>/.
#
# This file uses `set -u` without pipefail because crash detection pipes AIR dumps into `grep -q`;
# SIGPIPE from the early exit must not turn a match into a failure.

set -u

# ---- Fool-proofing: direct engine calls (missing suite ENV) exit gracefully ----
_missing=()
for _v in ZIG_CO_SUITE_DIR ZIG_CO_SUITE_MODE; do
    [ -n "${!_v:-}" ] || _missing+=("$_v")
done
if [ "${#_missing[@]}" -gt 0 ]; then
    echo "ERROR: run.sh is an engine, not a runnable (missing suite ENV: ${_missing[*]})." >&2
    echo "  Run one of: ./work/run-{tests,reject,probe,bug,shape}.sh  ([-jN] [keyword...])" >&2
    echo "  (./work/run-unit.sh drives zig build test-unit instead and takes a test filter)" >&2
    exit 2
fi
case "$ZIG_CO_SUITE_MODE" in
    forward|reverse) ;;
    *) echo "ERROR: ZIG_CO_SUITE_MODE must be forward|reverse, got '$ZIG_CO_SUITE_MODE'." >&2; exit 2 ;;
esac
unset _v _missing

ARGS=()
# Each stage3 compile already uses worker threads, so default to half the cores (2..16).
# ZIG_CO_RUN_JOBS or -jN override it.
if [ -n "${ZIG_CO_RUN_JOBS:-}" ]; then
    JOBS="$ZIG_CO_RUN_JOBS"
else
    JOBS=$(nproc 2>/dev/null || echo 4)
    JOBS=$((JOBS / 2))
    [ "$JOBS" -lt 2 ] && JOBS=2
    [ "$JOBS" -gt 16 ] && JOBS=16
fi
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
# Directory and cache environment comes from lib/dir.sh.
# shellcheck source=lib/dir.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/dir.sh"
# shellcheck source=lib/optimize-mode.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/optimize-mode.sh"

DIR="$ZIG_CO_SUITE_DIR"
# Short suite name: tests-reject -> reject, tests-probe -> probe; nested corpora use their last
# component.
SHORT="${DIR#tests-}"
SHORT="${SHORT##*/}"
if [ ! -d "$PROJ_ROOT/$DIR" ]; then
    echo "ERROR: suite directory not found: $DIR" >&2; exit 2
fi

# Run directory layout and pruning live in lib/dir.sh; this engine adds the pid lock for
# background polling.
mkdir -p "$LOG_ROOT"
RUN_ROOT="${ZIG_CO_RUN_ROOT:-$LOG_ROOT}"   # where this run's directory lands (gates redirect it)
mkdir -p "$RUN_ROOT"
# The lock lives in the run root so nested runs under a private ZIG_CO_RUN_ROOT do not collide.
PID_FILE="$RUN_ROOT/run-${SHORT}.pid"

# One matrix per suite at a time protects the run directory and symlink from concurrent writes.
zig_co_lock "$PID_FILE" "$SHORT matrix"

zig_co_run_dir "$SHORT" "$LOG_ROOT"
LOG_FILE="$RUN_DIR/matrix.log"
echo $$ > "$PID_FILE"
exec > >(tee "$LOG_FILE") 2>&1
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

Z_BASE="$PROJ_ROOT/build/stage3/bin/zig"
Z="${ZIG_CO_ZIG:-$Z_BASE}"
# shellcheck source=lib/source-stamp.sh
source "$PROJ_ROOT/work/lib/source-stamp.sh"
SOURCE_STAMP="$(zig_co_source_stamp_path "$PROJ_ROOT")"

# ===== Test cache isolation =====
# Use the project-private tests cache pair before running any compiler; otherwise the staleness
# check would compile the build runner into the host cache outside the project's budgets and locks.
zig_co_use_cache tests/local
TEST_CACHE="$ZIG_LOCAL_CACHE_DIR"
TEST_GCACHE="$ZIG_GLOBAL_CACHE_DIR"

# Staleness check: compare the fingerprint recorded by build.sh with the current tree.
# ZIG_CO_ALLOW_STALE=1 admits an unbuilt tree explicitly.
if [ -z "${ZIG_CO_ZIG:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    recorded=$(cat "$SOURCE_STAMP" 2>/dev/null || echo none)
    current=$(zig_co_source_fingerprint "$PROJ_ROOT" "$Z_BASE")
    if [ "$recorded" != "$current" ]; then
        echo "ERROR: compiler $Z_BASE does not match the current sources, $SHORT results untrusted." >&2
        echo "  rebuild first: ./work/build.sh ; or ZIG_CO_ALLOW_STALE=1 to admit explicitly." >&2
        exit 2
    fi
fi
# Version-stamp guard: clear the tests local cache and the shared stage3 global when the compiler
# binary changes. The stamp lives under work/log so cache trimming cannot erase it.
STAMP_FILE="$LOG_ROOT/.test-cache-stamp"
mkdir -p "$(dirname "$STAMP_FILE")"
Z_STAMP="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
old_stamp=$(cat "$STAMP_FILE" 2>/dev/null || echo none)
if [ "$old_stamp" != "$Z_STAMP" ]; then
    # Only the top-level owner clears caches; a nested run shares them with its siblings.
    if [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ]; then
        echo "=== cache isolation: compiler changed, but this run does not own the cache (ZIG_CO_CACHE_KEEP=1); deferring the clear ==="
    else
        echo "=== cache isolation: compiler changed, clearing test caches ==="
        rm -rf "$TEST_CACHE" "$TEST_GCACHE"
        printf '%s' "$Z_STAMP" > "$STAMP_FILE"
    fi
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
# ZIG_CO_ZFLAGS: extra zig compile flags passed to every unit.
# shellcheck disable=SC2206
ZFLAGS=(${ZIG_CO_ZFLAGS:-})
# ZIG_CO_IR: keep each unit's LLVM module (`pre` or `opt`) in the run directory. `opt` follows
# the optimize level in ZIG_CO_ZFLAGS, so use `-OReleaseFast` for optimization-level readings.
# Use ZIG_CO_NO_BATCH=1 for per-case modules; a failed compile leaves no module to read.
IR_MODE="${ZIG_CO_IR:-}"
case "$IR_MODE" in
    "" | pre | opt) ;;
    *) echo "ZIG_CO_IR must be pre or opt (got '$IR_MODE')" >&2; exit 2 ;;
esac
if [ -n "$IR_MODE" ] && [ "$ZIG_CO_SUITE_MODE" = reverse ]; then
    echo "ZIG_CO_IR=$IR_MODE is forward-only: a rejected case produces no module" >&2
    exit 2
fi

# Keep link temporaries inside the project.
zig_co_tmpdir

# Keep the newest ZIG_CO_LOG_KEEP run directories for this suite.
zig_co_run_prune "$SHORT" "$LOG_ROOT"
# Refuse to start with less than 4G free in the run root; a full disk corrupts compile results.
avail_m=$(df -m "$RUN_ROOT" 2>/dev/null | awk 'NR==2{print $4}')
if [ "${avail_m:-0}" -lt 4096 ]; then
    echo "ERROR: $RUN_ROOT only ${avail_m}M free (need >= 4G). Clean up and retry, or point ZIG_CO_RUN_ROOT= at a big disk." >&2
    exit 3
fi
# Compile budget is per unit and run budget per case; release modes get the wider compile budget.
OPT_MODE="$(zig_co_optimize_mode "${ZFLAGS[@]}")" || exit 2
CC_T="${ZIG_CO_RUN_COMPILE_TIMEOUT:-$(zig_co_default_compile_budget "$OPT_MODE")}"
RUN_T="${ZIG_CO_RUN_TIMEOUT:-10}"

# ===== Case table =====
# With a plan, one compilation unit may serve several cases; each case still runs in its own
# process with its own verdict. Without a plan, each case is its own unit.
CASE_NAMES=()
CASE_UNIT_IDS=()
CASE_RUN_ARGS=()
declare -A CASE_UNIT_OF=() UNIT_PATH=() UNIT_CASES=() UNIT_SEEN=()
JOB_UNITS=()

append_case() {
    local name="$1" unit_path="$2" unit="$3" run_arg="$4" index
    case "$name" in
        "" | *[!A-Za-z0-9._-]*) echo "ERROR: bad case name '$name' in $DIR plan" >&2; exit 2 ;;
    esac
    case "$unit" in
        "" | *[!A-Za-z0-9._-]*) echo "ERROR: bad unit name '$unit' for case '$name'" >&2; exit 2 ;;
    esac
    if [ -n "${CASE_UNIT_OF[$name]+x}" ]; then
        echo "ERROR: duplicate case '$name' in $DIR plan" >&2; exit 2
    fi
    if [ -n "${UNIT_PATH[$unit]+x}" ] && [ "${UNIT_PATH[$unit]}" != "$unit_path" ]; then
        echo "ERROR: unit '$unit' names two files: ${UNIT_PATH[$unit]} and $unit_path" >&2; exit 2
    fi
    UNIT_PATH[$unit]="$unit_path"
    index=${#CASE_NAMES[@]}
    CASE_NAMES+=("$name")
    CASE_UNIT_IDS+=("$unit")
    CASE_RUN_ARGS+=("$run_arg")
    CASE_UNIT_OF[$name]="$unit"
    UNIT_CASES[$unit]="${UNIT_CASES[$unit]:-}${UNIT_CASES[$unit]:+ }$index"
}

load_plan() {
    local plan="$1" line name unit_path unit run_arg lineno=0
    [ -f "$plan" ] || { echo "ERROR: case plan not found: $plan" >&2; exit 2; }
    while IFS=$'\t' read -r name unit_path unit run_arg || [ -n "${name}${unit_path}${unit}${run_arg}" ]; do
        lineno=$((lineno + 1))
        case "$name" in "" | \#*) continue ;; esac
        [ -n "$unit_path" ] && [ -n "$unit" ] || {
            echo "ERROR: malformed plan row $lineno in $plan (want case, unit_path, unit, run_arg)" >&2
            exit 2
        }
        [ "$run_arg" = "-" ] && run_arg=""
        match_name "$name" || continue
        append_case "$name" "$unit_path" "$unit" "$run_arg"
    done <"$plan"
}

collect_cases() {
    local f name
    for f in "$PROJ_ROOT/$DIR"/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        append_case "$name" "$DIR/$name.zig" "$name" ""
    done
}

build_jobs() {
    local i unit
    JOB_UNITS=()
    for i in "${!CASE_NAMES[@]}"; do
        unit="${CASE_UNIT_IDS[$i]}"
        [ -n "${UNIT_SEEN[$unit]+x}" ] && continue
        UNIT_SEEN[$unit]=1
        JOB_UNITS+=("$unit")
    done
}

unit_path_abs() {
    case "$1" in
        /*) printf '%s' "$1" ;;
        *) printf '%s/%s' "$PROJ_ROOT" "$1" ;;
    esac
}

# Filter AIR dump lines before scanning for crash signatures so dump text cannot trigger a false
# CRASH; diagnostics anchor at file:line:col.
crash_hint() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null \
        | grep -qiE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable'
}
crash_hint_line() {
    local f="$1"
    grep -vE 'Begin Function AIR|End Function AIR|^[[:space:]]*%[0-9]+' "$f" 2>/dev/null \
        | grep -m1 -iE 'panicked|internal compiler error|llvm error|segmentation fault|reached unreachable' \
        | tr -d '\r'
}
first_error_line() {
    local f="$1"
    grep -m1 -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | tr -d '\r'
}
# Count additional compile-error lines beyond the first.
later_error_count() {
    local f="$1" total
    total=$(grep -c -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null) || total=0
    [ -z "$total" ] && total=0
    if [ "$total" -gt 1 ]; then echo $((total - 1)); else echo 0; fi
}
error_suffix() {
    local n
    n=$(later_error_count "$1")
    [ "$n" -gt 0 ] && printf '  [+%d more error line(s)]' "$n"
    return 0
}

# Exit 124 is timeout; any 128+signal (including SIGKILL from OOM) is a crash.
is_crash_rc() {
    [ "$1" -ge 128 ]
}

# Compile one unit once, then run each selected case in its own process. A compile failure fans
# out to every selected case in the unit.
run_unit() {
    local unit="$1" f cl cc rc verdict detail idx cname arg rl
    f="$(unit_path_abs "${UNIT_PATH[$unit]}")"
    cl="$RUN_DIR/t_${unit}.c.log"
    if [ "$ZIG_CO_SUITE_MODE" = reverse ]; then
        if timeout "$CC_T" $Z build-exe "$f" "${ZFLAGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
            verdict="COMPILED"; detail="should have been rejected but compiled"
        else
            cc=$?
            if [ $cc -eq 124 ]; then
                verdict="TIMEOUT"; detail="compile timeout(>${CC_T}s)"
            elif is_crash_rc $cc || crash_hint "$cl"; then
                verdict="CRASH"; detail="compiler crash rc=$cc $(crash_hint_line "$cl")"
            else
                verdict="REJECT"; detail="$(first_error_line "$cl")$(error_suffix "$cl")"
            fi
        fi
        printf '%s\n' "$verdict" >"$RUN_DIR/t_${unit}.status"
        for idx in ${UNIT_CASES[$unit]}; do
            cname="${CASE_NAMES[$idx]}"
            echo "$verdict $cname: $detail"
        done
        return
    fi

    local extra_args=()
    # @cImport cases need libc linkage for include-path probing.
    case "$unit" in
        *c-import*) extra_args=(-lc) ;;
    esac
    case "$IR_MODE" in
        pre) extra_args+=(--verbose-llvm-ir="$RUN_DIR/t_${unit}.pre.ll") ;;
        opt) extra_args+=(-femit-llvm-ir="$RUN_DIR/t_${unit}.opt.ll") ;;
        "") ;;
    esac
    if timeout "$CC_T" $Z build-exe "$f" "${ZFLAGS[@]}" "${extra_args[@]}" -femit-bin="$RUN_DIR/t_$unit" >"$cl" 2>&1; then
        printf 'ok\n' >"$RUN_DIR/t_${unit}.status"
        for idx in ${UNIT_CASES[$unit]}; do
            cname="${CASE_NAMES[$idx]}"
            arg="${CASE_RUN_ARGS[$idx]}"
            rl="$RUN_DIR/t_${cname}.r.log"
            # Run binaries inside the run directory so relative writes land in the evidence tree.
            if [ -n "$arg" ]; then
                (cd "$RUN_DIR" && timeout "$RUN_T" "./t_$unit" "$arg") >"$rl" 2>&1
            else
                (cd "$RUN_DIR" && timeout "$RUN_T" "./t_$unit") >"$rl" 2>&1
            fi
            rc=$?
            if [ $rc -eq 0 ]; then
                echo "PASS $cname"
            elif [ $rc -eq 124 ]; then
                echo "RUNFAIL $cname: run timeout(>${RUN_T}s)"
            else
                echo "RUNFAIL $cname: run failed rc=$rc $(tail -1 "$rl" | tr -d '\r')"
            fi
        done
        # Delete the binary after its cases run; reruns hit the compile cache.
        rm -f "$RUN_DIR/t_$unit"
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            verdict="TIMEOUT"; detail="compile timeout(>${CC_T}s)"
        elif is_crash_rc $cc || crash_hint "$cl"; then
            verdict="CRASH"; detail="compiler crash rc=$cc $(crash_hint_line "$cl")"
        else
            verdict="REJECT"; detail="$(first_error_line "$cl")$(error_suffix "$cl")"
        fi
        printf '%s\n' "$verdict" >"$RUN_DIR/t_${unit}.status"
        for idx in ${UNIT_CASES[$unit]}; do
            cname="${CASE_NAMES[$idx]}"
            echo "$verdict $cname: $detail"
        done
    fi
}

# verdict line -> count category
classify() {
    case "$1" in
        PASS*) echo pass ;;
        REJECT*) echo reject ;;
        COMPILED*) echo compiled ;;
        RUNFAIL*) echo runfail ;;
        TIMEOUT*) echo timeout ;;
        CRASH*) echo crash ;;
        *) echo other ;;
    esac
}

# green set by MODE: forward expects PASS, reverse expects REJECT; everything else red.
is_green() {
    if [ "$ZIG_CO_SUITE_MODE" = reverse ]; then
        [ "$1" = reject ]
    else
        [ "$1" = pass ]
    fi
}

record_red() {
    REDS+=("$1")
    case "$2" in
        reject) REJECTED+=("$1") ;;
        compiled) COMPILED_LIST+=("$1") ;;
        runfail) RUNFAILED+=("$1") ;;
        timeout) TIMEOUTS+=("$1") ;;
        crash) CRASHED+=("$1") ;;
    esac
}

pool_launch() {
    local out
    out="$RUN_DIR/_zjob_c${idx}.out"
    OUTFILES[$idx]="$out"
    # Drop job stderr so bash's signal-status line cannot masquerade as a verdict.
    (run_unit "${JOB_UNITS[$idx]}" >"$out") 2>/dev/null &
    PIDS+=("$!")
    idx=$((idx+1))
}

# Slot-pool scheduler and in-order verdict collection: one job per compilation unit.
pool_run() {
    local unit_total i kind name line cname done_pid pid found idx unit
    local -a vlines remaining unit_case_indices
    local -A by_name
    unit_total=${#JOB_UNITS[@]}
    [ "$unit_total" -eq 0 ] && return 0
    idx=0
    OUTFILES=()
    PIDS=()
    while [ "$idx" -lt "$unit_total" ] && [ "${#PIDS[@]}" -lt "$JOBS" ]; do
        pool_launch
    done
    # Reap by finished pid (`-p`), not by a counter that can drift.
    while [ "${#PIDS[@]}" -gt 0 ]; do
        done_pid=""
        wait -n -p done_pid || true
        if [ -z "$done_pid" ]; then
            sleep 0.01
            continue
        fi
        remaining=()
        for pid in "${PIDS[@]}"; do
            [ "$pid" = "$done_pid" ] || remaining+=("$pid")
        done
        PIDS=("${remaining[@]}")
        while [ "$idx" -lt "$unit_total" ] && [ "${#PIDS[@]}" -lt "$JOBS" ]; do
            pool_launch
        done
    done
    for i in $(seq 0 $((unit_total - 1))); do
        unit="${JOB_UNITS[$i]}"
        # Classify only verdict-shaped lines.
        vlines=()
        while IFS= read -r line; do
            case "$line" in
                PASS\ *|REJECT\ *|COMPILED\ *|RUNFAIL\ *|TIMEOUT\ *|CRASH\ *) vlines+=("$line") ;;
            esac
        done <"${OUTFILES[$i]}"
        by_name=()
        for line in "${vlines[@]}"; do
            name=$(echo "$line" | awk '{print $2}')
            name="${name%:}"
            by_name[$name]="$line"
        done
        read -r -a unit_case_indices <<<"${UNIT_CASES[$unit]}"
        for idx in "${unit_case_indices[@]}"; do
            cname="${CASE_NAMES[$idx]}"
            if [ -n "${by_name[$cname]+x}" ]; then
                line="${by_name[$cname]}"
                kind=$(classify "$line")
                CNT[$kind]=$((CNT[$kind]+1))
                is_green "$kind" || record_red "$cname" "$kind"
                echo "$line"
            else
                CNT[runfail]=$((CNT[runfail]+1))
                record_red "$cname" runfail
                echo "RUNFAIL $cname: no verdict from unit $unit (scheduler anomaly?)"
            fi
        done
        # Surface lines that name no case of this unit; they are evidence, not verdicts.
        for name in "${!by_name[@]}"; do
            found=0
            for idx in "${unit_case_indices[@]}"; do
                [ "${CASE_NAMES[$idx]}" = "$name" ] && { found=1; break; }
            done
            [ "$found" -eq 1 ] || echo "  stray: ${by_name[$name]}"
        done
        rm -f "${OUTFILES[$i]}"
    done
}

if [ -n "${ZIG_CO_SUITE_PLAN:-}" ]; then
    if [ "$ZIG_CO_SUITE_MODE" != "forward" ]; then
        echo "ERROR: ZIG_CO_SUITE_PLAN is forward-only (mode=$ZIG_CO_SUITE_MODE)" >&2
        exit 2
    fi
    [ -f "$ZIG_CO_SUITE_PLAN" ] || { echo "ERROR: case plan not found: $ZIG_CO_SUITE_PLAN" >&2; exit 2; }
    cp "$ZIG_CO_SUITE_PLAN" "$RUN_DIR/case-plan.tsv" || { echo "ERROR: could not copy case plan" >&2; exit 2; }
    load_plan "$ZIG_CO_SUITE_PLAN"
else
    collect_cases
fi
build_jobs
CASE_TOTAL=${#CASE_NAMES[@]}
UNIT_TOTAL=${#JOB_UNITS[@]}
# A filter matching no case is an error, not a green run.
if [ "$CASE_TOTAL" -eq 0 ]; then
    echo "ERROR: no cases matched in $DIR/ (filter: ${FILTER_ARGS[*]:-<none>})" >&2
    # Name optimize-mode exclusions separately from a misspelled filter.
    if [ -f "$RUN_DIR/case-plan.tsv" ]; then
        grep -h '^# mode-scope:' "$RUN_DIR/case-plan.tsv" >&2 || true
    fi
    echo "  the filter is an OR of substrings; check the keywords before reading this as green." >&2
    exit 2
fi
echo "=== $SHORT matrix start: $CASE_TOTAL cases in $UNIT_TOTAL units, $JOBS slots, mode=$ZIG_CO_SUITE_MODE ==="
# Record the flags and budgets that produced these logs.
echo "--- compile flags: ${ZFLAGS[*]:-<none>} (optimize mode: $OPT_MODE, unit compile budget: ${CC_T}s) ---"
# Print optimize-mode exclusions alongside the summary that smaller total.
if [ -f "$RUN_DIR/case-plan.tsv" ]; then
    grep -h '^# mode-scope:' "$RUN_DIR/case-plan.tsv" 2>/dev/null || true
fi

declare -A CNT=([pass]=0 [reject]=0 [compiled]=0 [runfail]=0 [timeout]=0 [crash]=0 [other]=0)
declare -a REDS=() REJECTED=() COMPILED_LIST=() RUNFAILED=() TIMEOUTS=() CRASHED=()
pool_run

echo ""
echo "work dir (logs): $RUN_DIR"

# Show failure details directly; a compile failure is shown once per unit.
declare -A SEEN_COMPILE_DETAIL=()
show_detail() {
    local n="$1" unit f status
    unit="${CASE_UNIT_OF[$n]:-$n}"
    f="$RUN_DIR/t_${unit}.c.log"
    status=$(cat "$RUN_DIR/t_${unit}.status" 2>/dev/null || echo missing)
    if [ "$status" != "ok" ] && [ "$status" != "COMPILED" ]; then
        [ -n "${SEEN_COMPILE_DETAIL[$unit]+x}" ] && return
        SEEN_COMPILE_DETAIL[$unit]=1
        if first_error_line "$f" | grep -q .; then
            echo "  > $n (unit $unit) - compile error lines:"
            grep -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | head -6 | sed 's/^/      /'
            return
        fi
        if crash_hint "$f"; then
            echo "  > $n (unit $unit) - compiler crash stack tail:"
            tail -6 "$f" | sed 's/^/      /'
            return
        fi
        echo "  > $n (unit $unit) - compile failure ($status):"
        tail -6 "$f" 2>/dev/null | sed 's/^/      /'
        return
    fi
    f="$RUN_DIR/t_${n}.r.log"
    if [ -s "$f" ]; then
        echo "  > $n - run output tail:"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  > $n - see $RUN_DIR/ for details"
    fi
}
if [ ${#REDS[@]} -gt 0 ]; then
    echo "---- failure details ----"
    for n in "${REDS[@]}"; do show_detail "$n"; done
fi
[ ${#REJECTED[@]} -gt 0 ] && echo "reject: ${REJECTED[*]}"
[ ${#COMPILED_LIST[@]} -gt 0 ] && echo "compiled: ${COMPILED_LIST[*]}"
[ ${#RUNFAILED[@]} -gt 0 ] && echo "runfail: ${RUNFAILED[*]}"
[ ${#TIMEOUTS[@]} -gt 0 ] && echo "timeout: ${TIMEOUTS[*]}"
[ ${#CRASHED[@]} -gt 0 ] && echo "crash: ${CRASHED[*]}"
[ ${#REDS[@]} -gt 0 ] && echo "failed: ${REDS[*]}"
echo "matrix log: $LOG_FILE"
echo "==== $SHORT summary ===="
echo "pass=${CNT[pass]} reject=${CNT[reject]} compiled=${CNT[compiled]} runfail=${CNT[runfail]} timeout=${CNT[timeout]} crash=${CNT[crash]} (total=$CASE_TOTAL)"
# Accounting invariant: every classified verdict lands in a named bucket.
counted=$((CNT[pass]+CNT[reject]+CNT[compiled]+CNT[runfail]+CNT[timeout]+CNT[crash]+CNT[other]))
if [ "$counted" -ne "$CASE_TOTAL" ] || [ "${CNT[other]}" -ne 0 ]; then
    echo "SUITE-ACCOUNTING-ERROR: ${counted} classified vs total=${CASE_TOTAL}, other=${CNT[other]}"
    exit 1
fi
# Exit explicitly: 0 all green, 1 any red.
if [ ${#REDS[@]} -gt 0 ]; then
    exit 1
fi
exit 0
