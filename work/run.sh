#!/bin/bash
# run.sh -- unified test-matrix engine (never called directly).
# The suite entry points run-tests.sh / run-reject.sh / run-probe.sh / run-bug.sh share one
# CLI ([-jN] [keyword...]) and exec this engine; run-shape.sh runs it between generating its
# corpus and reading the verdict back. run-unit.sh is the one entry point that does not come
# here: the compiler's own unit tests run through `zig build test-unit`, and share the run
# directory, lock, cache and prune contract rather than the engine. The suite identity travels
# via exactly two ENV vars (not CLI) so wrapper CLIs stay unambiguous:
#   ZIG_CO_SUITE_DIR   case directory, e.g. tests / tests-reject / tests-probe / tests-bug
#   ZIG_CO_SUITE_MODE  forward (cases should compile and run clean)
#                      reverse (cases should be rejected at compile time)
#   ZIG_CO_SUITE_PLAN  optional TSV: case -> unit_path -> unit -> run_arg. When set, one unit is
#                      compiled once and every selected case still runs in its own process; when
#                      unset, each .zig file is its own unit (the original matrix contract).
# Everything else derives from the directory name: the last path component,
# with a leading "tests-" removed when the full suite path starts with it
# (tests -> tests, tests-reject -> reject, tests-probe -> probe).
# That becomes the log tag run-<short>, the banner "<short> matrix start", the
# summary "==== <short> summary ====", and the per-run directory
# work/log/run-<short>-<stamp>/ holding the transcript (matrix.log) plus the
# per-case evidence.
#
# Verdicts (same words for every suite; the green set depends on MODE):
#   PASS      compiled and ran successfully                       forward: green
#   REJECT    compiler rejected the program gracefully            reverse: green
#   COMPILED  compiled, but MODE=reverse expected a rejection     reverse only; red
#   RUNFAIL   run failure / run timeout / accounting error                red
#   TIMEOUT   compiler exceeded the compile budget                        red
#   CRASH     compiler crashed (any 128+signal, e.g. SIGABRT/SIGSEGV/SIGKILL, or a
#             panic/ICE signature in the log)                             red
# Summary line (identical shape everywhere):
#   pass=P reject=R compiled=C runfail=F timeout=T crash=X (total=N)
# A final invariant checks pass+reject+compiled+runfail+timeout+crash+other == total,
# so no verdict can ever be silently dropped from the summary.

# -u only, and no pipefail anywhere in this file: the crash hint pipes whole AIR dumps into
# `grep -q`, where the early exit gives the producer SIGPIPE and pipefail would read 141 as "no
# crash" -- the failure mode that hides a crash instead of reporting one.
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
# The pool carries one compiler process per slot, and each stage3 build already uses its own worker
# threads. Half the cores keeps the matrix off the machine's throat; the old fixed 16 on a 12-core
# host spent materially more CPU for a few seconds of wall time. ZIG_CO_RUN_JOBS or -jN override it.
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
# Directory contract, cache budgets and the environment that points the compiler at them: one
# implementation in lib/dir.sh (docs/conventions.md section 1).
# shellcheck source=lib/dir.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/dir.sh"
# shellcheck source=lib/optimize-mode.sh
source "$(cd "$(dirname "$0")" && pwd)/lib/optimize-mode.sh"

DIR="$ZIG_CO_SUITE_DIR"
# tests -> tests, tests-reject -> reject, tests-probe -> probe. A nested corpus
# is named by its last component, so its run directory
# and lock stay one flat name under work/log.
SHORT="${DIR#tests-}"
SHORT="${SHORT##*/}"
if [ ! -d "$PROJ_ROOT/$DIR" ]; then
    echo "ERROR: suite directory not found: $DIR" >&2; exit 2
fi

# -- Self-contained logging (work/log/ rules): callers never redirect manually --
# The layout itself -- one directory per run, the newest-first symlink, the keep-newest-N prune --
# lives in lib/dir.sh so every entry point (this engine, run-unit.sh, the cross-target matrix,
# the gate runner) keeps the same one. This file only adds the lock and the pid file that background polling
# reads: while kill -0 $(cat work/log/run-<short>.pid); do sleep 15; done
mkdir -p "$LOG_ROOT"
RUN_ROOT="${ZIG_CO_RUN_ROOT:-$LOG_ROOT}"   # where this run's directory lands (gates redirect it)
mkdir -p "$RUN_ROOT"
# The lock lives in the run root, not the log dir: a gate runs this engine under a private
# ZIG_CO_RUN_ROOT, and four gates running at once would otherwise collide on one filename and
# refuse each other for no reason. The serialization that matters is "one matrix per set of run
# directories", which is exactly what a per-root lock expresses. With the default root the path is
# still work/log/run-<suite>.pid, which is what background polling reads.
PID_FILE="$RUN_ROOT/run-${SHORT}.pid"

# One matrix per suite at a time. Two would race in several ways: the newest-N prune would delete a
# directory the other run is still writing (its per-case files, then its verdict collection,
# disappear), and both would rewrite the same symlink.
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
# The caches are project-private (lib/dir.sh), never the default ~/.cache/zig: this fork and stock
# zig both report "0.15.2", cache manifests key on the version string, and entries reused across
# binaries surface as false compile errors, easily misjudged as code bugs.
# This comes before the staleness check below because that check runs a compiler: it asks the
# compiler to evaluate `build.zig -Dprint-source-stamp`, which compiles the build runner first. With
# the pair unset at that point the entry lands in `./.zig-cache` and `~/.cache/zig` -- outside this
# tree's budgets, its trims and the group lock -- and nothing else in this tree would own it. The
# value it proves is the tests group's business anyway: it changes exactly when the compiler does.
zig_co_use_cache tests/local
TEST_CACHE="$ZIG_LOCAL_CACHE_DIR"
TEST_GCACHE="$ZIG_GLOBAL_CACHE_DIR"

# Staleness check: the compiler must have been built from the sources as they are now, or
# $SHORT results are untrusted. Compares the fingerprint recorded by build.sh against a
# fresh one. Timestamps cannot answer this question, because git pull and branch checkouts
# rewrite file times without changing content.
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
# Version-stamp guard: the caches auto-clear after a compiler rebuild. The stamp is the binary's
# sha256, so a rebuild with identical content still hits, and any content change clears even when
# the mtime did not (git operations, clock skew). It clears the shared stage3 global too, because
# entries built by the old binary are exactly what the stamp says is stale.
#
# The stamp lives outside both caches. Trimming the global cache drops the whole directory, so a
# stamp stored inside it would vanish and look like a compiler change on the next run, throwing away
# the local cache for nothing. work/log is already ignored and never pruned.
STAMP_FILE="$LOG_ROOT/.test-cache-stamp"
mkdir -p "$(dirname "$STAMP_FILE")"
Z_STAMP="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
old_stamp=$(cat "$STAMP_FILE" 2>/dev/null || echo none)
if [ "$old_stamp" != "$Z_STAMP" ]; then
    # Clearing is cache maintenance, and only a run that owns the cache may do it. A nested run (a
    # gate's pins, an isolated probe) shares this cache with the processes that started it: clearing
    # here deletes entries a sibling is compiling out of -- after `build.sh --full` the next gate run
    # lost compiler_rt mid-link and two gates went red for a cache that was never corrupt. The stamp
    # stays stale too, so the next top-level run still performs the clear it is owed.
    if [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ]; then
        echo "=== cache isolation: compiler changed, but this run does not own the cache (ZIG_CO_CACHE_KEEP=1); deferring the clear ==="
    else
        echo "=== cache isolation: compiler changed, clearing test caches ==="
        rm -rf "$TEST_CACHE" "$TEST_GCACHE"
        printf '%s' "$Z_STAMP" > "$STAMP_FILE"
    fi
fi
mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
# ZIG_CO_ZFLAGS: passthrough extra zig compile flags (e.g. --verbose-llvm-ir).
# Note: --verbose-air/--debug-log need enable_debug_extensions, silently no output
# on stage3 (dev=llvm_only slimmed) - AIR forensics go through
# ZIG_CO_ZFLAGS="--debug-log z_lowering" (log.debug always available).
# shellcheck disable=SC2206
ZFLAGS=(${ZIG_CO_ZFLAGS:-})
# ZIG_CO_IR: keep each compilation unit's LLVM module as evidence in the run directory, `pre` (the
# module the lowering pass emits) or `opt` (after LLVM's pipeline). `opt` is the pipeline of the
# level this matrix compiles, and the matrix compiles Debug: without an -O level in ZIG_CO_ZFLAGS
# the two stages differ only in being post-pipeline, and an optimization-shape reading would be
# wrong. A batch unit's module carries several cases, so a per-case reader opts out with
# ZIG_CO_NO_BATCH=1. The flag has to name a per-unit path, which ZIG_CO_ZFLAGS cannot (one fixed
# string for every unit), and that is the only reason this is an engine variable: a corpus-wide
# reader (`work/instruments/loop-census.py`) classifies the lowered zfns from these modules
# instead of compiling the corpus a second time. A unit that fails to compile leaves no module
# behind, so a reader must treat absence as "skipped", not as "clean".
IR_MODE="${ZIG_CO_IR:-}"
case "$IR_MODE" in
    "" | pre | opt) ;;
    *) echo "ZIG_CO_IR must be pre or opt (got '$IR_MODE')" >&2; exit 2 ;;
esac
if [ -n "$IR_MODE" ] && [ "$ZIG_CO_SUITE_MODE" = reverse ]; then
    echo "ZIG_CO_IR=$IR_MODE is forward-only: a rejected case produces no module" >&2
    exit 2
fi

# Link temp files likewise converge into the project (same rationale, one implementation).
zig_co_tmpdir

# Per-run cleanup keeps the newest ZIG_CO_LOG_KEEP run directories (default: just this one), so a
# long series of matrices does not accumulate without bound. The lock above rules out a second
# same-suite run, so nothing else can be writing the directories this removes.
zig_co_run_prune "$SHORT" "$LOG_ROOT"
# Disk pre-check: refuse to run with RUN_ROOT free < 4G. On a full disk the compile
# products and link temps have nowhere to land and verdict lines get lost, so failures
# come out wide and silent.
avail_m=$(df -m "$RUN_ROOT" 2>/dev/null | awk 'NR==2{print $4}')
if [ "${avail_m:-0}" -lt 4096 ]; then
    echo "ERROR: $RUN_ROOT only ${avail_m}M free (need >= 4G). Clean up and retry, or point ZIG_CO_RUN_ROOT= at a big disk." >&2
    exit 3
fi
# Budgets: the compile cap is per compilation unit (one or more cases sharing a plan unit), the
# run cap is per case. They are no longer verdict-correctness knobs: pass/reject/runfail measured
# identical at 60s and 900s, with timeout=0 either way. Exceeding CC_T now means a genuine hang.
# The default scales with the optimize mode rather than trusting the caller to export a number:
# every release mode runs LLVM's aggressive pipeline and needs a wider hang bound (the rule and
# the mirror of the compiler's -O parsing live in lib/optimize-mode.sh).
OPT_MODE="$(zig_co_optimize_mode "${ZFLAGS[@]}")" || exit 2
CC_T="${ZIG_CO_RUN_COMPILE_TIMEOUT:-$(zig_co_default_compile_budget "$OPT_MODE")}"
RUN_T="${ZIG_CO_RUN_TIMEOUT:-10}"

# ===== Case table =====
# A plan (ZIG_CO_SUITE_PLAN) lets several cases share one compilation unit. The unit is compiled
# once; every case still runs in its own process and keeps its own verdict. Without a plan each
# case is its own unit, which is the original matrix contract and still the shape of every suite
# except tests/.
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

# CRASH false-positive guard: with --verbose-air, the compile log holds
# full AIR dumps whose error-set names OperationAborted / panic strings / unreach
# instructions trip bare-keyword grep. Filter AIR dump lines first (section marks +
# %number-led instruction lines), then match in diagnostic context. True error lines
# anchor at file:line:col (normal zig diagnostics always this shape, never in AIR
# dumps).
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
# Additional compile-error lines beyond the first. A case may legitimately carry several
# errors (e.g. `zcall outside zfn` plus the must-contain error of an unrelated zfn in the
# same file); the matrix line surfaces the count instead of leaving the rest visible only in
# the log, where the per-case annotation is checked against the error text.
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

# Crash detection: exit 124 = timeout, any 128+signal (134 SIGABRT, 139 SIGSEGV, 137 SIGKILL from
# the OOM killer, ...) = crash. The 128+signal sweep is needed because a SIGKILLed compiler (OOM
# under pool parallelism) would otherwise fall through to REJECT and pass for a graceful guard.
is_crash_rc() {
    [ "$1" -ge 128 ]
}

# One compilation unit. The unit may carry several cases: compile once, then run each selected
# case in its own process (with its run argument, when it has one). A compile failure is fanned out
# to every selected case in the unit because there is no per-case binary to run.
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
    # Note: @cImport cases need libc linkage (include path probing depends on -lc).
    case "$unit" in
        *cimport*) extra_args=(-lc) ;;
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
            # The binary runs inside this run's own directory: a case that writes a relative path
            # (the fs cases) then lands in the evidence directory it belongs to, instead of
            # wherever the caller happened to stand.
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
        # Delete the binary after all its cases ran (~8M per unit): the run logs already archive the
        # verdict basis and a rerun hits the compile cache, whereas keeping binaries costs ~1.6G per
        # matrix round.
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
    # Drop the job's stderr: when a compile dies from a signal, bash appends its own
    # "<script>: line N: PID Aborted <cmd>" status report, which would otherwise land
    # in the OUT file and masquerade as an extra verdict line.
    (run_unit "${JOB_UNITS[$idx]}" >"$out") 2>/dev/null &
    PIDS+=("$!")
    idx=$((idx+1))
}

# Slot-pool scheduler + in-order verdict collection. A job is a compilation unit; its OUT file
# carries one verdict line per selected case in that unit. Fills all slots, then replaces each
# finished job immediately (wait -n), so one slow unit never stalls the rest.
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
    # Reap by identity, not by a hand-kept counter: `wait -n` on a busy machine can return
    # without a job to report, and a count that decrements anyway reaches zero while jobs are
    # still writing -- the collector then reads an empty file and a passing case is called a
    # scheduler anomaly. `-p` names the job that finished, so the set only shrinks by a job
    # that really finished.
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
        # Only verdict-shaped lines count. Anything else is stray output (bash job-status reports,
        # compiler noise) and must never be classified.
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
# A filter that matches nothing is a misspelled keyword or a renamed case, never a green run: the
# filter is an OR of substrings, so an empty match means the intended cases were not found.
if [ "$CASE_TOTAL" -eq 0 ]; then
    echo "ERROR: no cases matched in $DIR/ (filter: ${FILTER_ARGS[*]:-<none>})" >&2
    # A case the optimize mode excluded is absent from the plan, so the filter cannot match it.
    # Naming the exclusion here keeps that answer distinct from a misspelled keyword.
    if [ -f "$RUN_DIR/case-plan.tsv" ]; then
        grep -h '^# mode-scope:' "$RUN_DIR/case-plan.tsv" >&2 || true
    fi
    echo "  the filter is an OR of substrings; check the keywords before reading this as green." >&2
    exit 2
fi
echo "=== $SHORT matrix start: $CASE_TOTAL cases in $UNIT_TOTAL units, $JOBS slots, mode=$ZIG_CO_SUITE_MODE ==="
# Provenance for future forensics: an outsized per-case log is only explicable with the
# flags that produced it (e.g. --verbose-llvm-ir dumps the whole module into every .c.log), and a
# TIMEOUT is only readable next to the budget it exceeded.
echo "--- compile flags: ${ZFLAGS[*]:-<none>} (optimize mode: $OPT_MODE, unit compile budget: ${CC_T}s) ---"
# The plan says which cases the optimize mode left out. Printing it here keeps a smaller total
# readable next to the summary it explains, instead of leaving it in the generator's stdout, which
# runs before this engine's transcript exists.
if [ -f "$RUN_DIR/case-plan.tsv" ]; then
    grep -h '^# mode-scope:' "$RUN_DIR/case-plan.tsv" 2>/dev/null || true
fi

declare -A CNT=([pass]=0 [reject]=0 [compiled]=0 [runfail]=0 [timeout]=0 [crash]=0 [other]=0)
declare -a REDS=() REJECTED=() COMPILED_LIST=() RUNFAILED=() TIMEOUTS=() CRASHED=()
pool_run

echo ""
echo "work dir (logs): $RUN_DIR"

# Red-case error details dumped directly: compile errors -> error: lines; crashes ->
# stack tails; run failures -> output tails (log bodies fully kept in RUN_DIR). A compile failure is
# shown once per unit: every case in that unit carries the same failure and repeating the same
# tail per case would drown the useful run-failure rows.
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
# Accounting invariant: every classified verdict must land in a named bucket. A hit
# here means a classify() result missed the summary echo (silent undercount).
counted=$((CNT[pass]+CNT[reject]+CNT[compiled]+CNT[runfail]+CNT[timeout]+CNT[crash]+CNT[other]))
if [ "$counted" -ne "$CASE_TOTAL" ] || [ "${CNT[other]}" -ne 0 ]; then
    echo "SUITE-ACCOUNTING-ERROR: ${counted} classified vs total=${CASE_TOTAL}, other=${CNT[other]}"
    exit 1
fi
# Explicit exit codes: 0=all green; 1=any red. Ending on a trailing [ ] expression would
# instead return that test's value, which reads as red exactly when everything passed.
if [ ${#REDS[@]} -gt 0 ]; then
    exit 1
fi
exit 0
