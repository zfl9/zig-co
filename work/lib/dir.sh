# dir.sh -- shared directory, cache, lock and run-root helpers for work scripts.
#
# Sourced, not executed. Sets PROJ_ROOT, CACHE_ROOT, LOG_ROOT and TMP_ROOT, and exports
# PYTHONDONTWRITEBYTECODE. Callers obtain cache paths through zig_co_cache / zig_co_use_cache so
# ZIG_LOCAL_CACHE_DIR and ZIG_GLOBAL_CACHE_DIR reach every compiler they start; command-line
# --cache-dir still overrides them for a single invocation.
#
# Cache groups live under work/cache/<group>/{local,global}; one flock per group lives under
# work/tmp/locks. Trimming removes a whole group directory and only runs before work starts.
# ZIG_CO_CACHE_KEEP=1 disables trimming for one run.

# Find the repository root by its marker rather than counting `..` levels, matching lib/repo.py.
_zig_co_find_root() {
    local here="$1"
    while [ "$here" != "/" ]; do
        if [ -e "$here/.git" ]; then
            printf '%s' "$here"
            return 0
        fi
        here="$(dirname "$here")"
    done
    return 1
}

_zig_co_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJ_ROOT="$(_zig_co_find_root "$_zig_co_lib_dir")" || {
    echo "dir.sh: no .git above $_zig_co_lib_dir; run this from inside the repository" >&2
    return 1
}
CACHE_ROOT="$PROJ_ROOT/work/cache"
LOG_ROOT="$PROJ_ROOT/work/log"
TMP_ROOT="$PROJ_ROOT/work/tmp"
export PYTHONDONTWRITEBYTECODE=1

# Budget in megabytes for one cache group (first path component under work/cache).
zig_co_cache_budget() {
    case "$1" in
        local) echo "${ZIG_CO_LOCAL_CACHE_MB:-1024}" ;;
        global) echo "${ZIG_CO_GLOBAL_CACHE_MB:-1024}" ;;
        build) echo "${ZIG_CO_BUILD_CACHE_MB:-1024}" ;;
        tests) echo "${ZIG_CO_TESTS_CACHE_MB:-128}" ;;
        unit) echo "${ZIG_CO_UNIT_CACHE_MB:-768}" ;;
        gates) echo "${ZIG_CO_GATES_CACHE_MB:-384}" ;;
        cross) echo "${ZIG_CO_CROSS_CACHE_MB:-128}" ;;
        probes) echo "${ZIG_CO_PROBES_CACHE_MB:-128}" ;;
        source-ast) echo "${ZIG_CO_SOURCE_AST_CACHE_MB:-256}" ;;
        *)
            echo "zig_co_cache: no cache group '$1' (see the tree at the top of lib/dir.sh)" >&2
            return 1
            ;;
    esac
}

# Cache groups in documentation order; the hygiene gate uses this list as its definition.
zig_co_cache_groups() {
    printf '%s\n' local global build tests unit gates cross probes source-ast
}

# zig_co_cache_lock [group...]
#
# Lock the named cache groups, or all groups when none are given. Nested scripts inherit
# ZIG_CO_CACHE_LOCKED_GROUPS and reuse only groups their parent already holds. Lock files live
# outside work/cache so trimming cannot delete them. ZIG_CO_CACHE_LOCK_WAIT=0 fails on a busy group
# instead of waiting.
zig_co_cache_lock() {
    local group lock fd held
    local -a groups=()
    if [ "$#" -eq 0 ]; then
        mapfile -t groups < <(zig_co_cache_groups)
    else
        groups=("$@")
    fi
    held="${ZIG_CO_CACHE_LOCKED_GROUPS:-}"
    if [ -n "$held" ]; then
        for group in "${groups[@]}"; do
            case " $held " in
                *" $group "*) ;;
                *)
                    echo "ERROR: nested cache user needs '$group', but the owner holds: $held" >&2
                    echo "hint: a wrapper that launches another run owner takes the whole tree first" >&2
                    echo "      (zig_co_trim_all), which is what makes a group it never names legal." >&2
                    return 2
                    ;;
            esac
        done
        return 0
    fi
    command -v flock >/dev/null 2>&1 || {
        echo "ERROR: flock (util-linux) is required for the cache lock" >&2
        return 2
    }
    mkdir -p "$TMP_ROOT/locks"
    local known
    known="$(zig_co_cache_groups | tr '\n' ' ')"
    # A fixed order is what keeps two multi-group callers from acquiring in opposite directions.
    while IFS= read -r group; do
        case " $known " in
            *" $group "*) ;;
            *)
                echo "ERROR: unknown cache group '$group'" >&2
                return 2
                ;;
        esac
        lock="$TMP_ROOT/locks/$group.lock"
        exec {fd}>"$lock"
        if ! flock -n "$fd"; then
            if [ "${ZIG_CO_CACHE_LOCK_WAIT:-1}" = "0" ]; then
                echo "ERROR: cache group '$group' is busy (lock $lock); another cache-using script is running." >&2
                return 2
            fi
            echo "=== cache group '$group' is busy; waiting for the current run to finish ===" >&2
            if ! flock "$fd"; then
                echo "ERROR: could not acquire cache group '$group' (lock $lock)" >&2
                return 2
            fi
        fi
        held="${held:+$held }$group"
    done < <(printf '%s\n' "${groups[@]}" | LC_ALL=C sort -u)
    ZIG_CO_CACHE_LOCKED_GROUPS="$held"
    export ZIG_CO_CACHE_LOCKED_GROUPS
}

# Trim one cache directory to a budget. Low-level helper; prefer zig_co_cache. A pool owner that
# already trimmed exports ZIG_CO_CACHE_TRIMMED so child processes leave the tree alone.
zig_co_trim_cache() {
    local dir="$1" budget_m="$2" used
    [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ] && return 0
    [ "${ZIG_CO_CACHE_TRIMMED:-}" = "1" ] && return 0
    [ -d "$dir" ] || return 0
    used=$(du -sm "$dir" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$budget_m" ]; then
        # Keep notices on stderr; own stdout is captured as a cache path.
        echo "=== cache clear: $dir ${used}M > ${budget_m}M, rebuild wholesale ===" >&2
        rm -rf "$dir"
        mkdir -p "$dir"
    fi
}

# zig_co_trim_all
#
# Lock and trim every group once, then export ZIG_CO_CACHE_TRIMMED for child processes.
zig_co_trim_all() {
    local group
    zig_co_cache_lock || return 1
    for group in $(zig_co_cache_groups); do
        zig_co_trim_cache "$CACHE_ROOT/$group" "$(zig_co_cache_budget "$group")" || return 1
    done
    ZIG_CO_CACHE_TRIMMED=1
    export ZIG_CO_CACHE_TRIMMED
}

# zig_co_cache <key>
#
# Create and print work/cache/<key>, trimming that group once per process.
zig_co_cache() {
    local key="$1" group="${1%%/*}" dir guard
    dir="$CACHE_ROOT/$key"
    mkdir -p "$dir"
    guard="_zig_co_trimmed_${group//-/_}"
    if [ -z "${!guard:-}" ]; then
        zig_co_trim_cache "$CACHE_ROOT/$group" "$(zig_co_cache_budget "$group")" || return 1
        eval "$guard=1"
    fi
    printf '%s' "$dir"
}

# zig_co_use_cache <local key> [global key]
#
# Lock the groups and export ZIG_LOCAL_CACHE_DIR / ZIG_GLOBAL_CACHE_DIR. The global defaults to the
# shared stage3 cache; pass another key only for a different compiler generation.
zig_co_use_cache() {
    local global_key="${2:-global}"
    zig_co_cache_lock "${1%%/*}" "${global_key%%/*}" || return 1
    export ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
    ZIG_LOCAL_CACHE_DIR="$(zig_co_cache "$1")" || return 1
    ZIG_GLOBAL_CACHE_DIR="$(zig_co_cache "$global_key")" || return 1
}
# Compiler path: ZIG_CO_ZIG if set, otherwise the tree's ./zig.
zig_co_zig() {
    printf '%s' "${ZIG_CO_ZIG:-$PROJ_ROOT/zig}"
}

# zig_co_run_dir <suite> [log_root]
#
# Create run-<suite>-<stamp> under ZIG_CO_RUN_ROOT or log_root and update the newest-run symlink in
# the same root. Sets RUN_STAMP and RUN_DIR.
zig_co_run_dir() {
    local suite="$1" log_root="${2:-$LOG_ROOT}" run_root
    RUN_STAMP="$(date +%m%d-%H%M%S)"
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    mkdir -p "$run_root"
    RUN_DIR="$run_root/run-${suite}-${RUN_STAMP}"
    mkdir -p "$RUN_DIR"
    # Keep the pointer in the run's own root; repointing the shared root would leak a nested run
    # into the shared log tree.
    ln -sfn "run-${suite}-${RUN_STAMP}" "$run_root/run-${suite}"
}

# zig_co_run_prune <suite> [log_root] [keep]
#
# Keep the newest <keep> runs of this suite, excluding the current run by path. Match the stamp
# digits so a shorter suite name cannot prune a longer suite's directories.
zig_co_run_prune() {
    local suite="$1" log_root="${2:-$LOG_ROOT}" keep="${3:-${ZIG_CO_LOG_KEEP:-1}}" run_root
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    find "$run_root" -maxdepth 1 -name "run-${suite}-[0-9][0-9][0-9][0-9]-[0-9]*" -type d ! -path "$RUN_DIR" \
        -printf '%T@ %p\n' 2>/dev/null |
        sort -rn | tail -n +"$keep" | awk '{print $2}' | xargs -r rm -rf
}

# zig_co_workdir <tool>
#
# Recreate work/tmp/<tool>/ and print it. The path stays stable for tools whose cache key includes
# the build root, while its contents are discarded on each entry.
zig_co_workdir() {
    local tool="$1"
    mkdir -p "$TMP_ROOT"
    WORKDIR="$TMP_ROOT/$tool"
    rm -rf "$WORKDIR"
    mkdir -p "$WORKDIR"
    printf '%s' "$WORKDIR"
}

# zig_co_scratch_dir <tool>
#
# Create work/tmp/<tool>-<stamp>/, point work/tmp/<tool> at it, prune older runs to
# ZIG_CO_SCRATCH_KEEP, and print the directory.
zig_co_scratch_dir() {
    local tool="$1" keep="${2:-}"
    mkdir -p "$TMP_ROOT"
    SCRATCH_STAMP="$(date +%m%d-%H%M%S)"
    SCRATCH="$TMP_ROOT/${tool}-${SCRATCH_STAMP}"
    mkdir -p "$SCRATCH"
    ln -sfn "${tool}-${SCRATCH_STAMP}" "$TMP_ROOT/$tool"
    if [ -n "$keep" ]; then
        zig_co_scratch_prune "$tool" "$keep"
    else
        zig_co_scratch_prune "$tool"
    fi
    printf '%s' "$SCRATCH"
}

# zig_co_scratch_prune <tool> [keep]
zig_co_scratch_prune() {
    local tool="$1" keep="${2:-${ZIG_CO_SCRATCH_KEEP:-1}}"
    [ -d "$TMP_ROOT" ] || return 0
    find "$TMP_ROOT" -maxdepth 1 -name "${tool}-*" -type d ! -path "$SCRATCH" \
        -printf '%T@ %p\n' 2>/dev/null |
        sort -rn | tail -n +"$keep" | awk '{print $2}' | xargs -r rm -rf
}

# zig_co_tmpdir
#
# Export TMPDIR=work/tmp/transient and expire entries older than two hours.
zig_co_tmpdir() {
    export TMPDIR="$TMP_ROOT/transient"
    mkdir -p "$TMPDIR"
    find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
}

# zig_co_lock <pid file> <what>
#
# Exit 2 when the pid in <pid file> is alive; otherwise record this shell's pid. The caller removes
# the file in its EXIT trap. A stale pid file is replaced.
zig_co_lock() {
    local pid_file="$1" what="$2" holder
    mkdir -p "$(dirname "$pid_file")"
    if [ -s "$pid_file" ]; then
        holder="$(cat "$pid_file" 2>/dev/null)"
        if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
            echo "ERROR: a $what is already running (pid $holder); wait for it." >&2
            echo "  If that pid is a leftover, remove $pid_file." >&2
            exit 2
        fi
    fi
    echo $$ >"$pid_file"
}
