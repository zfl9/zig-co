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
# Everything else derives from the directory name (short name = DIR minus the
# "tests-" prefix): log tag run-<short>, banner "<short> matrix start", summary
# "==== <short> summary ====", per-run directory work/log/run-<short>-<stamp>/
# holding the transcript (matrix.log) plus the per-case evidence.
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
JOBS="${ZIG_CO_RUN_JOBS:-16}"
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
# implementation in tools/lib/dir.sh (docs/conventions.md section 1).
# shellcheck source=tools/lib/dir.sh
source "$(cd "$(dirname "$0")" && pwd)/tools/lib/dir.sh"

DIR="$ZIG_CO_SUITE_DIR"
SHORT="${DIR#tests-}"   # tests -> tests, tests-reject -> reject, tests-probe -> probe
if [ ! -d "$PROJ_ROOT/$DIR" ]; then
    echo "ERROR: suite directory not found: $DIR" >&2; exit 2
fi

# -- Self-contained logging (work/log/ rules): callers never redirect manually --
# The layout itself -- one directory per run, the newest-first symlink, the keep-newest-N prune --
# lives in tools/lib/dir.sh so every entry point (this engine, run-unit.sh, the cross-target matrix,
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
# shellcheck source=tools/lib/source-stamp.sh
source "$PROJ_ROOT/work/tools/lib/source-stamp.sh"
SOURCE_STAMP="$(zig_co_source_stamp_path "$PROJ_ROOT")"

# Staleness check: the compiler must have been built from the sources as they are now, or
# $SHORT results are untrusted. Compares the fingerprint recorded by build.sh against a
# fresh one. Timestamps cannot answer this question, because git pull and branch checkouts
# rewrite file times without changing content.
# ZIG_CO_ALLOW_STALE=1 admits an unbuilt tree explicitly.
if [ -z "${ZIG_CO_ZIG:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
    recorded=$(cat "$SOURCE_STAMP" 2>/dev/null || echo none)
    current=$(zig_co_source_fingerprint "$PROJ_ROOT")
    if [ "$recorded" != "$current" ]; then
        echo "ERROR: compiler $Z_BASE does not match the current sources, $SHORT results untrusted." >&2
        echo "  rebuild first: ./work/build.sh ; or ZIG_CO_ALLOW_STALE=1 to admit explicitly." >&2
        exit 2
    fi
fi
Z="${ZIG_CO_ZIG:-$Z_BASE}"

# ===== Test cache isolation =====
# The caches are project-private (lib/dir.sh), never the default ~/.cache/zig: this fork and stock
# zig both report "0.15.2", cache manifests key on the version string, and entries reused across
# binaries surface as false compile errors, easily misjudged as code bugs.
# Version-stamp guard: the caches auto-clear after a compiler rebuild. The stamp is the binary's
# sha256, so a rebuild with identical content still hits, and any content change clears even when
# the mtime did not (git operations, clock skew). It clears the shared stage3 global too, because
# entries built by the old binary are exactly what the stamp says is stale.
zig_co_use_cache tests/local
TEST_CACHE="$ZIG_LOCAL_CACHE_DIR"
TEST_GCACHE="$ZIG_GLOBAL_CACHE_DIR"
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
# ZIG_CO_IR: keep each case's LLVM module as evidence in the run directory, `pre` (the module the
# lowering pass emits) or `opt` (after LLVM's pipeline). `opt` is the pipeline of the level this
# matrix compiles, and the matrix compiles Debug: without an -O level in ZIG_CO_ZFLAGS the two
# stages differ only in being post-pipeline, and an optimization-shape reading would be wrong.
# The flag has to name a per-case path, which
# ZIG_CO_ZFLAGS cannot (one fixed string for every case), and that is the only reason this is an
# engine variable: a corpus-wide reader (`work/tools/instruments/loop-census.py`) classifies the
# lowered zfns from these modules instead of compiling the corpus a second time. A case that fails
# to compile leaves no module behind, so a reader must treat absence as "skipped", not as "clean".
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
# Compile/run budgets, both wall-clock caps per case. They are no longer verdict-correctness
# knobs: pass/reject/runfail measured identical at 60s and 900s, with timeout=0 either way.
# Exceeding CC_T now means a genuine hang.
CC_T="${ZIG_CO_RUN_COMPILE_TIMEOUT:-60}"
RUN_T="${ZIG_CO_RUN_TIMEOUT:-10}"

collect_cases() {
    local f name
    for f in "$PROJ_ROOT/$DIR"/*.zig; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .zig)
        match_name "$name" || continue
        echo "$f"
    done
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

# Single-case verdict. Output: "<WORD> <name>[: detail]" to stdout.
# Crash detection (both modes): exit 124 = timeout, any 128+signal (134 SIGABRT, 139
# SIGSEGV, 137 SIGKILL from the OOM killer, ...) = crash. The 128+signal sweep is needed
# because a SIGKILLed compiler (OOM under 16-way parallelism) would otherwise fall through
# to REJECT and pass for a graceful semantic guard.
is_crash_rc() {
    [ "$1" -ge 128 ]
}
run_one() {
    local name="$1" f="$2" cl rl cc rc
    cl="$RUN_DIR/t_${name}.c.log"
    if [ "$ZIG_CO_SUITE_MODE" = reverse ]; then
        if timeout "$CC_T" $Z build-exe "$f" "${ZFLAGS[@]}" -fno-emit-bin >"$cl" 2>&1; then
            echo "COMPILED $name: should have been rejected but compiled"
        else
            cc=$?
            if [ $cc -eq 124 ]; then
                echo "TIMEOUT $name: compile timeout(>${CC_T}s)"
            elif is_crash_rc $cc || crash_hint "$cl"; then
                echo "CRASH $name: compiler crash rc=$cc $(crash_hint_line "$cl")"
            else
                echo "REJECT $name: $(first_error_line "$cl")$(error_suffix "$cl")"
            fi
        fi
        return
    fi
    rl="$RUN_DIR/t_${name}.r.log"
    # Note: @cImport cases need libc linkage (include path probing depends on -lc).
    local extra_args=()
    case "$name" in
        *cimport*) extra_args=(-lc) ;;
    esac
    case "$IR_MODE" in
        pre) extra_args+=(--verbose-llvm-ir="$RUN_DIR/t_${name}.pre.ll") ;;
        opt) extra_args+=(-femit-llvm-ir="$RUN_DIR/t_${name}.opt.ll") ;;
        "") ;;
    esac
    if timeout "$CC_T" $Z build-exe "$f" "${ZFLAGS[@]}" "${extra_args[@]}" -femit-bin="$RUN_DIR/t_$name" >"$cl" 2>&1; then
        # The binary runs inside this run's own directory: a case that writes a relative path (the
        # two fs cases do) then lands in the evidence directory it belongs to, instead of wherever
        # the caller happened to stand -- which put those files at the top of work/tmp, a tree with
        # no owner to remove them.
        if (cd "$RUN_DIR" && timeout "$RUN_T" "./t_$name") >"$rl" 2>&1; then
            echo "PASS $name"
        else
            rc=$?
            if [ $rc -eq 124 ]; then
                echo "RUNFAIL $name: run timeout(>${RUN_T}s)"
            else
                echo "RUNFAIL $name: run failed rc=$rc $(tail -1 "$rl" | tr -d '\r')"
            fi
        fi
        # Delete binaries right after verdict (~8M/case): the run logs already archive the
        # verdict basis and a rerun hits the compile cache in seconds, whereas keeping them
        # costs ~1.6G per matrix round.
        rm -f "$RUN_DIR/t_$name"
    else
        cc=$?
        if [ $cc -eq 124 ]; then
            echo "TIMEOUT $name: compile timeout(>${CC_T}s)"
        elif is_crash_rc $cc || crash_hint "$cl"; then
            echo "CRASH $name: compiler crash rc=$cc $(crash_hint_line "$cl")"
        else
            echo "REJECT $name: $(first_error_line "$cl")$(error_suffix "$cl")"
        fi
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
    (run_one "$(basename "${CASES[$idx]}" .zig)" "${CASES[$idx]}" > "$out") 2>/dev/null &
    PIDS+=("$!")
    idx=$((idx+1))
}

# Slot-pool scheduler + in-order verdict collection. Fills all slots, then replaces
# each finished job immediately (wait -n), so one slow case never stalls the rest.
# Per-case OUT files persist until read; the no-verdict guard counts the case as
# RUNFAIL (never lets cases vanish silently).
pool_run() {
    local total i kind name line cname done_pid pid
    local -a vlines remaining
    total=${#CASES[@]}
    [ "$total" -eq 0 ] && return 0
    idx=0
    OUTFILES=()
    PIDS=()
    while [ "$idx" -lt "$total" ] && [ "${#PIDS[@]}" -lt "$JOBS" ]; do
        pool_launch
    done
    # Reap by identity, not by a hand-kept counter: `wait -n` on a busy machine can return
    # without a job to report, and a count that decrements anyway reaches zero while jobs are
    # still writing -- the collector then reads an empty file and a passing case is called a
    # scheduler anomaly. `-p` names the job that finished, so the set only shrinks by a job
    # that really finished. (Reproduced before the fix: eight concurrent matrices lost
    # verdicts within two rounds; after it, none in thirty.)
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
        while [ "$idx" -lt "$total" ] && [ "${#PIDS[@]}" -lt "$JOBS" ]; do
            pool_launch
        done
    done
    for i in $(seq 0 $((total-1))); do
        # Only verdict-shaped lines count. Anything else is stray output (bash
        # job-status reports, compiler noise) and must never be classified.
        vlines=()
        while IFS= read -r line; do
            case "$line" in
                PASS\ *|REJECT\ *|COMPILED\ *|RUNFAIL\ *|TIMEOUT\ *|CRASH\ *) vlines+=("$line") ;;
            esac
        done < "${OUTFILES[$i]}"
        if [ "${#vlines[@]}" -eq 1 ]; then
            line="${vlines[0]}"
            kind=$(classify "$line")
            CNT[$kind]=$((CNT[$kind]+1))
            name=$(echo "$line" | awk '{print $2}')
            name="${name%:}"
            is_green "$kind" || record_red "$name" "$kind"
            echo "$line"
        else
            cname="$(basename "${CASES[$i]}" .zig)"
            CNT[runfail]=$((CNT[runfail]+1))
            record_red "$cname" runfail
            echo "RUNFAIL $cname: expected exactly 1 verdict, saw ${#vlines[@]} (scheduler anomaly?)"
            for line in "${vlines[@]}"; do echo "  stray: $line"; done
        fi
        rm -f "${OUTFILES[$i]}"
    done
}

mapfile -t CASES < <(collect_cases)
total=${#CASES[@]}
# A filter that matches nothing is a misspelled keyword or a renamed case, never a green run: the
# filter is an OR of substrings, so an empty match means the intended cases were not found.
if [ "$total" -eq 0 ]; then
    echo "ERROR: no cases matched in $DIR/ (filter: ${FILTER_ARGS[*]:-<none>})" >&2
    echo "  the filter is an OR of substrings; check the keywords before reading this as green." >&2
    exit 2
fi
echo "=== $SHORT matrix start: $total cases, $JOBS slots, mode=$ZIG_CO_SUITE_MODE ==="
# Provenance for future forensics: an outsized per-case log is only explicable with the
# flags that produced it (e.g. --verbose-llvm-ir dumps the whole module into every .c.log).
echo "--- compile flags: ${ZFLAGS[*]:-<none>} ---"

declare -A CNT=([pass]=0 [reject]=0 [compiled]=0 [runfail]=0 [timeout]=0 [crash]=0 [other]=0)
declare -a REDS=() REJECTED=() COMPILED_LIST=() RUNFAILED=() TIMEOUTS=() CRASHED=()
pool_run

echo ""
echo "work dir (logs): $RUN_DIR"

# Red-case error details dumped directly: compile errors -> error: lines; crashes ->
# stack tails; run failures -> output tails (log bodies fully kept in RUN_DIR).
show_detail() {
    local n="$1" f="$RUN_DIR/t_${n}.c.log"
    if first_error_line "$f" | grep -q .; then
        echo "  > $n - compile error lines:"
        grep -E '^[^[:space:]%#].*error:' "$f" 2>/dev/null | head -6 | sed 's/^/      /'
        return
    fi
    if crash_hint "$f"; then
        echo "  > $n - compiler crash stack tail:"
        tail -6 "$f" | sed 's/^/      /'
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
echo "pass=${CNT[pass]} reject=${CNT[reject]} compiled=${CNT[compiled]} runfail=${CNT[runfail]} timeout=${CNT[timeout]} crash=${CNT[crash]} (total=$total)"
# Accounting invariant: every classified verdict must land in a named bucket. A hit
# here means a classify() result missed the summary echo (silent undercount).
counted=$((CNT[pass]+CNT[reject]+CNT[compiled]+CNT[runfail]+CNT[timeout]+CNT[crash]+CNT[other]))
if [ "$counted" -ne "$total" ] || [ "${CNT[other]}" -ne 0 ]; then
    echo "SUITE-ACCOUNTING-ERROR: ${counted} classified vs total=${total}, other=${CNT[other]}"
    exit 1
fi
# Explicit exit codes: 0=all green; 1=any red. Ending on a trailing [ ] expression would
# instead return that test's value, which reads as red exactly when everything passed.
if [ ${#REDS[@]} -gt 0 ]; then
    exit 1
fi
exit 0
