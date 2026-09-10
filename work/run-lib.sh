#!/bin/bash
# run-lib.sh -- shared harness for work/run-{all,probe,bug}.sh
# Sourced, never executed. Requires bash 4.3+ (wait -n) / 4+ (${VAR^^}).
#
# Contract:
#   - Caller sets PROJ_ROOT, then sources this file, then calls lib_logging,
#     lib_staleness, lib_cache_env during setup (in that order; lib_cache_env
#     needs $Z, which lib_staleness leaves behind as before).
#   - Caller provides: collect_cases, run_one (all CASES item fields as args),
#     classify (verdict line -> kind word), record_list (kind, name ->
#     per-suite failed lists), case_name (case index -> display name).
#   - Caller declares CNT (assoc, suite keys), result-list arrays, CASES, JOBS,
#     RUN_DIR, GUARD_KIND, GUARD_SUFFIX, then calls pool_run.
# CLI/env/verdict/summary/log-path formats stay per-script; this lib unifies two
# rare-path messages (cache-changed notice, no-verdict guard suffix comes from
# the caller so those stay byte-identical).

# lib_logging <logprefix> <latestlink>: tee archive + pid file + EXIT trap.
lib_logging() {
    local prefix="$1" latest="$2"
    LOG_DIR="$PROJ_ROOT/work/log"; mkdir -p "$LOG_DIR"
    LOG_FILE="$LOG_DIR/${prefix}-$(date +%m%d-%H%M%S).log"
    PID_FILE="$LOG_DIR/${prefix}.pid"
    echo $$ > "$PID_FILE"
    ln -sf "$(basename "$LOG_FILE")" "$LOG_DIR/$latest"
    exec > >(tee "$LOG_FILE") 2>&1
    trap 'rm -f "$PID_FILE"; sleep 0.2' EXIT
}

# lib_staleness "<noun>": refuse on stale compiler (exit 2). Covers src/ and
# lib/std/ (AstGen/Sema live in the latter). ZIG_CO_ALLOW_STALE=1 admits.
lib_staleness() {
    local noun="$1" stale
    if [ -z "${ZIG_CO_Z:-}" ] && [ "${ZIG_CO_ALLOW_STALE:-}" != "1" ] && [ -x "$Z_BASE" ]; then
        stale=$(find "$PROJ_ROOT/work/zig-src/src" \
                     "$PROJ_ROOT/work/zig-src/lib/std/zig" \
                     -name '*.zig' -newer "$Z_BASE" -print -quit 2>/dev/null)
        if [ -n "$stale" ]; then
            echo "ERROR: compiler $Z_BASE older than newest sources (e.g. ${stale#$PROJ_ROOT/}), $noun." >&2
            echo "  rebuild first: ./work/build-fast.sh ; or ZIG_CO_ALLOW_STALE=1 to admit explicitly." >&2
            exit 2
        fi
    fi
    Z="${ZIG_CO_Z:-$Z_BASE}"
}

# lib_cache_env: project-private caches (never ~/.cache/zig: this fork and stock
# zig share the "0.15.2" version string, so cache manifests collide and old entries
# reused by new binaries surface as false compile errors - V64 lesson) with a
# sha256 version-stamp guard (same mtime different content, e.g. git ops / clock
# skew, always clears; 2026-09-06 hardened from mtime:size), plus ZFLAGS /
# CACHE_ARGS / TMPDIR. Sets: TEST_CACHE, TEST_GCACHE, Z_STAMP, STAMP_FILE,
# ZFLAGS (array), CACHE_ARGS (array), TMPDIR.
lib_cache_env() {
    TEST_CACHE="$PROJ_ROOT/.zig-cache"
    TEST_GCACHE="$PROJ_ROOT/.zig-global-cache"
    local old_stamp
    Z_STAMP="${Z}-$(sha256sum "$Z" 2>/dev/null | cut -d' ' -f1 || echo unknown)"
    STAMP_FILE="$TEST_GCACHE/.stamp"
    old_stamp=$(cat "$STAMP_FILE" 2>/dev/null || echo none)
    if [ "$old_stamp" != "$Z_STAMP" ]; then
        echo "=== cache isolation: compiler changed, clearing test caches ==="
        rm -rf "$TEST_CACHE" "$TEST_GCACHE"
    fi
    mkdir -p "$TEST_CACHE" "$TEST_GCACHE"
    printf '%s' "$Z_STAMP" > "$STAMP_FILE"
    # shellcheck disable=SC2206
    ZFLAGS=(${ZIG_CO_ZFLAGS:-})
    CACHE_ARGS=(--cache-dir "$TEST_CACHE" --global-cache-dir "$TEST_GCACHE")
    export TMPDIR="$PROJ_ROOT/work/tmp"
    mkdir -p "$TMPDIR"
}

pool_launch() {
    local item out
    item=(${CASES[$idx]})
    out="$RUN_DIR/_zjob_c${idx}.out"
    OUTFILES[$idx]="$out"
    (run_one "${item[@]}" > "$out" 2>&1) &
    idx=$((idx+1)); running=$((running+1))
}

# pool_run: slot-pool scheduler + in-order verdict collection. Fills all slots,
# then replaces each finished job immediately (wait -n), so one slow case never
# stalls the rest. Per-case OUT files persist until read; the no-verdict guard
# counts the case as GUARD_KIND (never lets cases vanish silently).
pool_run() {
    local total i got kind name line cname
    total=${#CASES[@]}
    [ "$total" -eq 0 ] && return 0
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
            CNT[$GUARD_KIND]=$((CNT[$GUARD_KIND]+1))
            cname="$(case_name "$i")"
            record_list "$GUARD_KIND" "$cname(no-verdict)"
            echo "${GUARD_KIND^^} $cname: job produced no verdict$GUARD_SUFFIX"
        fi
        rm -f "${OUTFILES[$i]}"
    done
}
