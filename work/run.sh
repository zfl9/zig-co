#!/bin/bash
# run.sh -- unified test-matrix engine (never called directly).
# Wrappers run-all.sh / run-probe.sh / run-bug.sh share one CLI ([-jN] [keyword...])
# and exec this engine; suite identity travels via ZIG_CO_SUITE_* ENV (not CLI) so
# wrapper CLIs stay unambiguous. Requires bash 4.3+ (wait -n) / 4+ (${VAR^^}).
#
# Naming: the ZIG_CO_SUITE_ prefix is collision-proof by construction (nothing else
# in the repo, the toolchain, or CI environments uses it) and visually distinct
# from the pre-existing ZIG_CO_RUN_T (run timeout, unrelated family - do not confuse
# the two). Exported suite ENV propagates into zig/build/test child processes;
# none of those read ZIG_CO_SUITE_*, so this is inert for them.
#
# Required suite ENV (engine validates; missing entries -> graceful exit 2, see below):
#   ZIG_CO_SUITE_START_LABEL    banner noun, e.g. "matrix" / "probe matrix" / "booked-bug matrix"
#   ZIG_CO_SUITE_SUMMARY_LABEL  summary noun, e.g. "summary" / "probe summary" / "booked-bug summary"
#   ZIG_CO_SUITE_DETAILS_TITLE  failure section title ("---- failure details ----" vs non-PASS variant)
#   ZIG_CO_SUITE_LOG_LABEL      "<label> log:" line prefix, e.g. "matrix" / "probe" / "bug matrix"
#   ZIG_CO_SUITE_EMPTY_MSG      no-cases message, e.g. "no cases matched" (+ suite hint variants)
#   ZIG_CO_SUITE_CASE_SPECS     "kind:dir ..." e.g. "tests:tests tests-fail:tests-fail"
#   ZIG_CO_SUITE_TAXONOMY       trio (PASS/FAIL/ABORT + expect-fail kinds) | quad (PASS/REJECT/CRASH/RUNFAIL)
#   ZIG_CO_SUITE_NEG_KINDS      kinds with inverted expect-fail semantics (trio only; set-but-empty for quad)
#   ZIG_CO_SUITE_BINPREFIX      per-case binary/log prefix: t | x  (trio expect-fail logs use tf_, hardcoded)
#   ZIG_CO_SUITE_RUNDIR_PREFIX  per-run dir prefix: zrun | zprobe | zb
#   ZIG_CO_SUITE_OUT_SUBDIR     work/run subdir: "" | probe | bug  (set-but-empty allowed)
#   ZIG_CO_SUITE_LOGTAG         log/pid prefix: run-all-llvm | run-probe | run-bug
#   ZIG_CO_SUITE_LATEST         latest-link name: run-all-latest.log | ...
#   ZIG_CO_SUITE_STALE_NOUN     staleness error noun phrase
#
# Suite-only extras (run-all heritage) stay gated on trio so probe/bug behavior is
# byte-identical to before: TMPDIR TTL cleanup, global-cache budget, disk pre-check,
# cimport -lc linkage, "work dir" line.

# ---- Fool-proofing: direct engine calls (missing suite ENV) exit gracefully ----
_missing=()
for _v in ZIG_CO_SUITE_START_LABEL ZIG_CO_SUITE_SUMMARY_LABEL ZIG_CO_SUITE_DETAILS_TITLE \
          ZIG_CO_SUITE_LOG_LABEL ZIG_CO_SUITE_EMPTY_MSG ZIG_CO_SUITE_CASE_SPECS \
          ZIG_CO_SUITE_TAXONOMY ZIG_CO_SUITE_BINPREFIX ZIG_CO_SUITE_RUNDIR_PREFIX \
          ZIG_CO_SUITE_LOGTAG ZIG_CO_SUITE_LATEST ZIG_CO_SUITE_STALE_NOUN; do
    [ -n "${!_v:-}" ] || _missing+=("$_v")
done
[ -n "${ZIG_CO_SUITE_NEG_KINDS+x}" ] || _missing+=("ZIG_CO_SUITE_NEG_KINDS")
[ -n "${ZIG_CO_SUITE_OUT_SUBDIR+x}" ] || _missing+=("ZIG_CO_SUITE_OUT_SUBDIR")
if [ "${#_missing[@]}" -gt 0 ]; then
    echo "ERROR: run.sh is an engine, not a runnable (missing suite ENV: ${_missing[*]})." >&2
    echo "  Run one of: ./work/run-all.sh | ./work/run-probe.sh | ./work/run-bug.sh  ([-jN] [keyword...])" >&2
    exit 2
fi
case "$ZIG_CO_SUITE_TAXONOMY" in
    trio|quad) ;;
    *) echo "ERROR: ZIG_CO_SUITE_TAXONOMY must be trio|quad, got '$ZIG_CO_SUITE_TAXONOMY'." >&2; exit 2 ;;
esac
for _spec in $ZIG_CO_SUITE_CASE_SPECS; do
    case "$_spec" in
        *:?*) ;;
        *) echo "ERROR: ZIG_CO_SUITE_CASE_SPECS entries must be kind:dir, got '$_spec'." >&2; exit 2 ;;
    esac
done
unset _v _missing _spec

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

# -- Self-contained logging (work/log/ rules): callers never redirect manually --
# pid file for background polling: while kill -0 $(cat work/log/<tag>.pid); do sleep 15; done
LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
LOG_FILE="$LOG_DIR/${ZIG_CO_SUITE_LOGTAG}-$(date +%m%d-%H%M%S).log"
PID_FILE="$LOG_DIR/${ZIG_CO_SUITE_LOGTAG}.pid"
echo $$ > "$PID_FILE"
ln -sf "$(basename "$LOG_FILE")" "$LOG_DIR/$ZIG_CO_SUITE_LATEST"
exec > >(tee "$LOG_FILE") 2>&1
trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT

# [slim V86] home-grown backends removed, always LLVM (-fllvm equals default).
Z_BASE="$PROJ_ROOT/work/zig-src/build/stage3/bin/zig"

# Staleness check: compiler binary older than newest sources -> results untrusted,
# refuse to run with an error. Covers src/ and lib/std/ (AstGen/Sema live in the
# latter). ZIG_CO_ALLOW_STALE=1 admits.
if [ -z "${ZIG_CO_Z:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    stale=$(find "$PROJ_ROOT/work/zig-src/src" \
                 "$PROJ_ROOT/work/zig-src/lib/std/zig" \
                 -name '*.zig' -newer "$Z_BASE" -print -quit 2>/dev/null)
    if [ -n "$stale" ]; then
        echo "ERROR: compiler $Z_BASE older than newest sources (e.g. ${stale#$PROJ_ROOT/}), $ZIG_CO_SUITE_STALE_NOUN." >&2
        echo "  rebuild first: ./work/build-fast.sh ; or ZIG_CO_ALLOW_STALE=1 to admit explicitly." >&2
        exit 2
    fi
fi
Z="${ZIG_CO_Z:-$Z_BASE}"

# ===== Test cache isolation (lesson: V64 matrix 128 false failures) =====
# Local+global caches always use project-private dirs, never default ~/.cache/zig:
# this fork and stock zig both report "0.15.2", cache manifests key on the version
# string -> entries collide; old entries reused by new binaries surface as false
# compile errors, easily misjudged as code bugs wasting triage.
# Version-stamp guard: caches auto-clear after compiler rebuilds. 2026-09-06 stamp
# hardened from mtime:size to sha256 (same content different mtime always hits; same
# mtime different content, e.g. git ops / clock skew, always clears).
TEST_CACHE="$PROJ_ROOT/.zig-cache"
TEST_GCACHE="$PROJ_ROOT/.zig-global-cache"
Z_STAMP="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
STAMP_FILE="$TEST_GCACHE/.stamp"
old_stamp=$(cat "$STAMP_FILE" 2>/dev/null || echo none)
if [ "$old_stamp" != "$Z_STAMP" ]; then
    echo "=== cache isolation: compiler changed, clearing test caches ==="
    rm -rf "$TEST_CACHE" "$TEST_GCACHE"
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
printf '%s' "$Z_STAMP" > "$STAMP_FILE"
if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    ZIG_CO_TEST_GC_BUDGET_M="${ZIG_CO_TEST_GC_BUDGET_M:-8192}"
    gc_size=$(du -sm "$TEST_GCACHE" 2>/dev/null | cut -f1)
    if [ "${gc_size:-0}" -gt "$ZIG_CO_TEST_GC_BUDGET_M" ]; then
        echo "=== cache clear: $TEST_GCACHE ${gc_size}M > ${ZIG_CO_TEST_GC_BUDGET_M}M, rebuild wholesale ==="
        rm -rf "$TEST_GCACHE"; mkdir -p "$TEST_GCACHE"
        printf '%s' "$Z_STAMP" > "$STAMP_FILE"
    fi
fi
# ZIG_CO_ZFLAGS: passthrough extra zig compile flags (e.g. --verbose-llvm-ir).
# Note: --verbose-air/--debug-log need enable_debug_extensions, silently no output
# on stage3 (dev=llvm_only slimmed) - AIR forensics go through
# ZIG_CO_ZFLAGS="--debug-log z_lower" (log.debug always available).
# shellcheck disable=SC2206
ZFLAGS=(${ZIG_CO_ZFLAGS:-})
CACHE_ARGS=(--cache-dir "$TEST_CACHE" --global-cache-dir "$TEST_GCACHE")

# Link temp files likewise converge into the project (same rationale).
export TMPDIR="$PROJ_ROOT/work/tmp"
mkdir -p "$TMPDIR"
if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    # V82-3d: link temp file TTL 6h too generous -> 2h; probe qd/ caches keep newest 2
    # pairs.
    find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
    if [ -d "$TMPDIR/qd" ]; then
        # Keep newest 3 entries (in-flight probe caches/binaries), delete the rest -
        # one-shot products.
        find "$TMPDIR/qd" -maxdepth 1 -mindepth 1 -printf '%T@ %p\n' 2>/dev/null | \
            sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
    fi
fi

OUT_DIR="${ZIG_CO_TMP:-$PROJ_ROOT/work/run${ZIG_CO_SUITE_OUT_SUBDIR:+/$ZIG_CO_SUITE_OUT_SUBDIR}}"
mkdir -p "$OUT_DIR" 2>/dev/null || OUT_DIR="${TMPDIR:-/tmp}"
# V82-3d: per-run dir cleanup keeps "newest 3, delete rest" (was mtime+3 days: dir
# mtime refreshes on every write, continuous matrix runs stay forever fresh -> 67
# dirs 61G bloat proven).
# Failure logs inside the newest 3 still reviewable; older verdicts double-archived by
# summary lines + log files.
find "$OUT_DIR" -maxdepth 1 -name "${ZIG_CO_SUITE_RUNDIR_PREFIX}_*" -type d -printf '%T@ %p\n' 2>/dev/null | \
    sort -rn | tail -n +4 | awk '{print $2}' | xargs -r rm -rf
if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    # Disk pre-check: refuse to run with OUT_DIR free < 4G. Full disks once caused wide
    # silent false failures (compile products/link temps nowhere to land, verdict lines
    # lost) (V64 lesson).
    avail_m=$(df -m "$OUT_DIR" 2>/dev/null | awk 'NR==2{print $4}')
    if [ "${avail_m:-0}" -lt 4096 ]; then
        echo "ERROR: $OUT_DIR only ${avail_m}M free (need >= 4G). Clean up and retry, or point ZIG_CO_TMP= at a big disk." >&2
        exit 3
    fi
fi
# Per-instance work dirs (PID isolation): concurrent matrices never overwrite/erase
# each other's outputs/binaries/logs (once lost 5 cases' verdict lines to shared
# _zjob files deleting each other).
RUN_DIR="$OUT_DIR/${ZIG_CO_SUITE_RUNDIR_PREFIX}_$$"
mkdir -p "$RUN_DIR" 2>/dev/null || RUN_DIR="$OUT_DIR"
CC_T="${ZIG_CO_CC_T:-300}"
RUN_T="${ZIG_CO_RUN_T:-60}"

collect_cases() {
    local spec kind dir f name
    for spec in $ZIG_CO_SUITE_CASE_SPECS; do
        kind="${spec%%:*}"; dir="${spec#*:}"
        for f in "$PROJ_ROOT/$dir"/*.zig; do
            [ -e "$f" ] || continue
            name=$(basename "$f" .zig)
            match_name "$name" || continue
            echo "$kind $name $f"
        done
    done
}

is_neg_kind() {
    case " $ZIG_CO_SUITE_NEG_KINDS " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

# CRASH false-positive guard (2026-09-06, quad only): with --verbose-air, .c.log
# holds full AIR dumps whose error-set names OperationAborted / panic strings /
# unreach instructions trip bare-keyword grep. Filter AIR dump lines first (section
# marks + %number-led instruction lines), then match in diagnostic context. True
# error lines anchor at file:line:col (normal zig diagnostics always this shape,
# never in AIR dumps).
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

# Single-case verdict. Output: "VERDICT  name[: detail]" to stdout.
run_one() {
    local kind="$1" name="$2" f="$3" cl rl cc rc pfx="$ZIG_CO_SUITE_BINPREFIX"
    if [ "$ZIG_CO_SUITE_TAXONOMY" = quad ]; then
        cl="$RUN_DIR/${pfx}_${name}.c.log"; rl="$RUN_DIR/${pfx}_${name}.r.log"
        if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" -femit-bin="$RUN_DIR/${pfx}_$name" >"$cl" 2>&1; then
            if timeout "$RUN_T" "$RUN_DIR/${pfx}_$name" >"$rl" 2>&1; then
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
            rm -f "$RUN_DIR/${pfx}_$name"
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
    elif is_neg_kind "$kind"; then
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
    else
        cl="$RUN_DIR/${pfx}_${name}.c.log"; rl="$RUN_DIR/${pfx}_${name}.r.log"
        # R2: @cImport tests need libc linkage (include path probing depends on -lc).
        # Trio-only rule (only tests/ ships cimport cases); kept explicit, not inferred.
        local extra_args=()
        if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
            case "$name" in
                *cimport*) extra_args=(-lc) ;;
            esac
        fi
        if timeout "$CC_T" $Z build-exe "$f" "${CACHE_ARGS[@]}" "${ZFLAGS[@]}" "${extra_args[@]}" -femit-bin="$RUN_DIR/${pfx}_$name" >"$cl" 2>&1; then
            if timeout "$RUN_T" "$RUN_DIR/${pfx}_$name" >"$rl" 2>&1; then
                echo "PASS $name"
            else
                echo "FAIL $name: run failed/timed out rc=$? $(tail -1 "$rl" | tr -d '\r')"
            fi
            # V82-3d: delete binaries right after pass/fail verdict (~8M/case) -
            # run logs already archive the verdict basis, reruns have compile cache
            # (seconds); otherwise 1.6G disk bloat per matrix round (67 zrun_ dirs 61G
            # proven).
            rm -f "$RUN_DIR/${pfx}_$name"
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
    fi
}

# verdict line -> count category
classify() {
    case "$ZIG_CO_SUITE_TAXONOMY/$1" in
        trio/PASS*) echo pass ;;
        trio/FAIL*) echo fail ;;
        trio/ABORT*) echo abort ;;
        quad/PASS*) echo pass ;;
        quad/REJECT*) echo reject ;;
        quad/CRASH*) echo crash ;;
        quad/RUNFAIL*|quad/TIMEOUT*) echo runfail ;;
        *) echo other ;;
    esac
}

record_list() {
    if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
        case "$1" in
            fail) FAILED+=("$2") ;;
            abort) ABORTED+=("$2") ;;
        esac
    else
        case "$1" in
            reject) REJECTED+=("$2") ;;
            crash) CRASHED+=("$2") ;;
            runfail) RUNFAILED+=("$2") ;;
        esac
    fi
}

# case_name <idx>: display name for the no-verdict guard (items are kind-first).
case_name() {
    local item=(${CASES[$1]})
    echo "${item[1]}"
}

pool_launch() {
    local item out
    item=(${CASES[$idx]})
    out="$RUN_DIR/_zjob_c${idx}.out"
    OUTFILES[$idx]="$out"
    (run_one "${item[@]}" > "$out" 2>&1) &
    idx=$((idx+1)); running=$((running+1))
}

# Slot-pool scheduler + in-order verdict collection. Fills all slots, then replaces
# each finished job immediately (wait -n), so one slow case never stalls the rest.
# Per-case OUT files persist until read; the no-verdict guard counts the case under
# the suite's failure kind (never lets cases vanish silently).
pool_run() {
    local total i got kind name line cname gkind
    total=${#CASES[@]}
    [ "$total" -eq 0 ] && return 0
    if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then gkind=fail; else gkind=runfail; fi
    idx=0; running=0
    OUTFILES=()
    while [ "$idx" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; do
        pool_launch
    done
    while [ "$running" -gt 0 ]; do
        wait -n
        running=$((running-1))
        while [ "$idx" -lt "$total" ] && [ "$running" -lt "$JOBS" ]; do
            pool_launch
        done
    done
    for i in $(seq 0 $((total-1))); do
        got=0
        while IFS= read -r line; do
            [ -z "$line" ] && continue
            got=1
            kind=$(classify "$line")
            CNT[$kind]=$((CNT[$kind]+1))
            name=$(echo "$line" | awk '{print $2}')
            name="${name%:}"
            record_list "$kind" "$name"
            echo "$line"
        done < "${OUTFILES[$i]}"
        if [ "$got" -eq 0 ]; then
            CNT[$gkind]=$((CNT[$gkind]+1))
            cname="$(case_name "$i")"
            record_list "$gkind" "$cname(no-verdict)"
            if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
                echo "FAIL $cname: job produced no verdict (OUT dir full or scheduler anomaly?)"
            else
                echo "RUNFAIL $cname: job produced no verdict"
            fi
        fi
        rm -f "${OUTFILES[$i]}"
    done
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
[ "$total" -eq 0 ] && { echo "$ZIG_CO_SUITE_EMPTY_MSG"; exit 0; }
echo "=== $ZIG_CO_SUITE_START_LABEL start: $total cases, $JOBS slot pool ==="

if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    declare -A CNT=([pass]=0 [fail]=0 [abort]=0)
    declare -a FAILED=() ABORTED=()
else
    declare -A CNT=([pass]=0 [reject]=0 [crash]=0 [runfail]=0)
    declare -a REJECTED=() CRASHED=() RUNFAILED=()
fi
pool_run

echo ""
if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    echo "work dir (logs): $RUN_DIR"
fi

# Failed-case error details dumped directly: compile errors -> error: lines; run failures
# -> output tails; no per-case RUN_DIR digging (log bodies still fully kept in RUN_DIR).
show_detail_trio() {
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
show_detail_quad() {
    local n="$1" base="$1" f pfx="$ZIG_CO_SUITE_BINPREFIX"
    f="$RUN_DIR/${pfx}_${base}.c.log"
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
    f="$RUN_DIR/${pfx}_${base}.r.log"
    if [ -s "$f" ]; then
        echo "  > $n - run output tail:"
        tail -3 "$f" | sed 's/^/      /'
    else
        echo "  > $n - see $RUN_DIR/ for details"
    fi
}
if [ "$ZIG_CO_SUITE_TAXONOMY" = trio ]; then
    if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
        echo "$ZIG_CO_SUITE_DETAILS_TITLE"
        for n in "${FAILED[@]}"; do show_detail_trio "$n"; done
        for n in "${ABORTED[@]}"; do
            base="${n%(expect-fail)}"
            echo "  > $n - compiler crash stack tail (t_${base}.c.log):"
            tail -5 "$RUN_DIR/t_${base}.c.log" 2>/dev/null | sed 's/^/      /'
        done
    fi
    [ ${#FAILED[@]} -gt 0 ] && echo "failed: ${FAILED[*]}"
    [ ${#ABORTED[@]} -gt 0 ] && echo "abort_compiler: ${ABORTED[*]}"
    echo "${ZIG_CO_SUITE_LOG_LABEL} log: $LOG_FILE"
    echo "==== $ZIG_CO_SUITE_SUMMARY_LABEL ===="
    echo "pass=${CNT[pass]} fail=${CNT[fail]} tests-fail_abort=${CNT[abort]}"
    # Explicit exit codes: 0=all green; 1=cases failed/compiler abort. (Scripts used to end
    # on a trailing [ ] expression's value - false exactly when all green -> rc=1, once
    # misread as "green but rc!=0".)
    if [ ${#FAILED[@]} -gt 0 ] || [ ${#ABORTED[@]} -gt 0 ]; then
        exit 1
    fi
    exit 0
else
    if [ ${#REJECTED[@]} -gt 0 ] || [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
        echo "$ZIG_CO_SUITE_DETAILS_TITLE"
        for n in "${REJECTED[@]}"; do show_detail_quad "$n"; done
        for n in "${CRASHED[@]}"; do show_detail_quad "$n"; done
        for n in "${RUNFAILED[@]}"; do show_detail_quad "$n"; done
        echo "reject: ${REJECTED[*]}"
        echo "crash: ${CRASHED[*]}"
        echo "runfail: ${RUNFAILED[*]}"
    fi
    echo "${ZIG_CO_SUITE_LOG_LABEL} log: $LOG_FILE"
    echo "==== $ZIG_CO_SUITE_SUMMARY_LABEL ===="
    echo "pass=${CNT[pass]} reject=${CNT[reject]} crash=${CNT[crash]} runfail=${CNT[runfail]} (total=$total)"
    if [ ${#CRASHED[@]} -gt 0 ] || [ ${#RUNFAILED[@]} -gt 0 ]; then
        exit 1
    fi
    exit 0
fi
