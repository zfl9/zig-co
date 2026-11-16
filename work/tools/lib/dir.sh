# dir.sh -- every directory a work script may use, and the environment that points the compiler at
# them (docs/conventions.md section 1: layout, cache tree and temp tree).
#
# Sourced, not executed; it sets PROJ_ROOT, CACHE_ROOT, LOG_ROOT and TMP_ROOT and exports the two
# variables that decide where the compiler reads and writes its caches:
#
#     source "$SCRIPT_DIR/../lib/dir.sh"
#     CACHE_LOCAL="$(zig_co_cache tests/local)"
#     CACHE_GLOBAL="$(zig_co_cache global)"
#
# Why the environment variables and not `--cache-dir`: both are honoured by every subcommand --
# build, build-exe, build-obj, run, test, cc (src/main.zig reads them in buildOutputType) and
# `zig build`, which resolves them and passes the result to the build runner's argv, so the whole
# child tree agrees. A flag reaches one invocation; an export reaches everything a script starts,
# including a compiler a case spawns. Command-line flags still win over the variables, so a script
# that needs several caches at once (four -O modes, four verifier injections) prefixes the one
# invocation instead of exporting.
#
# The cache tree, and the rule that produced it:
#
#     work/cache/local/             the default pair, for hand-run commands
#     work/cache/global/            shared by everything stage3 compiles
#     work/cache/build/local/       the build chain's own (zig1 -> zig2 -> stage3)
#     work/cache/build/global/
#     work/cache/tests/local/       the corpus matrix
#     work/cache/unit/local/        the compiler's unit tests
#     work/cache/gates/<name>/local one per gate that compiles
#     work/cache/cross/local/       the cross-target matrix
#     work/cache/probes/local/      the coroutine cost probes
#     work/cache/source-ast/local/  the AST bridge, which builds with this tree's compiler
#     work/cache/source-ast/global/
#     work/tmp/locks/<group>.lock   one flock per cache group; outside the trimmed tree on purpose
#
# The default pair is the one part of the tree that is not a role: `work/cache/local` is where a
# hand-run `./zig` keeps its local entries and `work/cache/global` the shared global ones. Scripts
# must name their role instead (the hygiene gate reads this file for the allowed names and fails a
# script that reaches for the pair), because a cache two consumers share turns a stale entry into a
# false verdict, and the clear events below are per role.
#
# A cache is keyed by content, not by who asked, so "which directory" is decided by what invalidates
# it -- the compiler generation, then the caller's clear events. One global per generation: the
# build chain's compilers and stage3 report the same version string, and manifests key on it, so
# entries from one can be served to the other. stage3's consumers instead share one global, because
# what they produce is literally the same artifacts (compiler_rt, the C headers) and three copies
# were being kept. All of a generation's globals are cleared together on a full rebuild; the locals
# are per caller because their clear events differ and each clear is wholesale.
#
# Budgets are a runaway guard, not a working limit: for a role group, budget = twice the measured
# size of one cold build of that consumer, rounded up, so a directory that has been trimmed is
# rebuilt once and then fits twice over. The default pair (`local`, `global`) instead takes one
# generous ceiling shared by both: its working set is small and nothing owns it, so wiping it
# mid-investigation is the failure worth avoiding, and a ceiling far above the working set costs
# only a later runaway notice. Either way the number must stay above the working set -- a budget
# below one cold build wipes the cache on nearly every run and is worse than no budget at all.
# Trimming drops a directory wholesale and only before work starts: zig's manifest bookkeeping has
# no stable mapping from an object name to the manifest that references it, so removing individual
# entries leaves dangling references, and pulling a directory out from under a running compiler is a
# crash, not a cold start.
#
# Sizes are megabytes of apparent size as `du -sm` reports them; ZIG_CO_CACHE_KEEP=1 disables
# trimming for one run (keeping a cache you are about to compare against).

# Find the repository root by its marker, not by counting `..` levels: a tool that spells its depth
# keeps working until the tree moves, at which point it silently points elsewhere. Same rule as
# lib/repo.py, so the shell and the Python tools can never disagree about where the root is.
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

# The budget that governs one cache group, i.e. the first path component under work/cache.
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

# The groups, in the order the documentation lists them. Read by the hygiene gate, so the set of
# allowed cache directories has one definition.
zig_co_cache_groups() {
    printf '%s\n' local global build tests unit gates cross probes source-ast
}

# zig_co_cache_lock [group...]
#
# Take an exclusive advisory lock for every named cache group; with no arguments, for every group in
# the tree. The lock file lives under work/tmp/locks, not work/cache, so trimming a group can never
# delete a lock file another process is holding. A top-level entry point calls this before it clears,
# trims or compiles; a nested script inherits ZIG_CO_CACHE_LOCKED_GROUPS and must not take a lock of
# its own. flock releases the lock when the process exits, so a killed run cannot leave a stale lock.
#
# The default is to wait for the owner and say which group is busy; ZIG_CO_CACHE_LOCK_WAIT=0 makes a
# collision fail immediately, which is what the lock gate uses.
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

# Trim one cache directory to a budget. The low-level rule; prefer zig_co_cache, which knows the
# budget of every group. Silent when the directory is absent or fits; says what it did when it
# fires, because an unexplained 700 MB rebuild is worse than the rebuild. A pool owner that already
# trimmed the tree exports ZIG_CO_CACHE_TRIMMED, and every process below it leaves the tree alone:
# a sibling that cleared a group would pull the directory out from under a compile that is using it.
zig_co_trim_cache() {
    local dir="$1" budget_m="$2" used
    [ "${ZIG_CO_CACHE_KEEP:-}" = "1" ] && return 0
    [ "${ZIG_CO_CACHE_TRIMMED:-}" = "1" ] && return 0
    [ -d "$dir" ] || return 0
    used=$(du -sm "$dir" 2>/dev/null | cut -f1)
    if [ "${used:-0}" -gt "$budget_m" ]; then
        # A notice, not a value: `zig_co_use_cache` assigns this function's stdout to the cache
        # variable, so a message on stdout would become part of the cache path.
        echo "=== cache clear: $dir ${used}M > ${budget_m}M, rebuild wholesale ===" >&2
        rm -rf "$dir"
        mkdir -p "$dir"
    fi
}

# zig_co_trim_all
#
# Trim every group to its budget, once, and mark the tree as trimmed for every process this one
# starts. The caller is an entry point that runs a pool of processes sharing the cache tree
# (gates.sh): trimmed lazily, each member would clear the group at its own moment, which is after
# its siblings have started compiling out of it.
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
# Print the absolute path of one cache, creating it, and trim its group to that group's budget once
# per process. <key> is the path below work/cache exactly as the tree above spells it: `global`,
# `tests/local`, `build/global`, `gates/<gate>/local`. Trimming once per group per process is what
# keeps a script that asks for a local and a global from running `du` twice over the same group, and
# keeps the trim ahead of the first compiler rather than between two of them.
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
# Export the two variables that decide where the compiler writes. The global defaults to the shared
# stage3 one; pass it explicitly only for another compiler generation (the build chain, the AST
# bridge). The bridge runs on the compiler this tree built, but it is a separate consumer whose
# entries are indexed spans rather than artifacts: it clears and trims on its own schedule, so it
# keeps its own pair instead of evicting stage3's compiler_rt entries.
zig_co_use_cache() {
    local global_key="${2:-global}"
    zig_co_cache_lock "${1%%/*}" "${global_key%%/*}" || return 1
    export ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR
    ZIG_LOCAL_CACHE_DIR="$(zig_co_cache "$1")" || return 1
    ZIG_GLOBAL_CACHE_DIR="$(zig_co_cache "$global_key")" || return 1
}

# zig_co_root_cache_strays [root]
#
# Print the cache directory a compiler left at the tree root, if any; nothing printed means clean.
# The one name that can look like a cache there is `.zig-cache`: a hand-run `./zig fmt` or
# `ast-check` creates it, so its presence is allowed as long as nothing but `tmp/` is under it.
# Entries under `o/`, `h/` or `z/` mean a real compile wrote there, and every compile this tree
# starts is supposed to be pointed at work/cache by the exported variables. The compiler's global
# cache has no name beside the sources: with ZIG_GLOBAL_CACHE_DIR unset it goes to the host's
# app-data directory, never to the tree root.
#
# build.sh warns about the name; the work-tree gate does not judge it, because an editor-driven
# compile (ZLS build-on-save, default local cache, cwd at the tree root) writes the same name
# without any script here starting it, so the tree cannot tell the two producers apart.
zig_co_root_cache_strays() {
    local root="${1:-$PROJ_ROOT}" leftover
    if [ -d "$root/.zig-cache" ]; then
        leftover="$(find "$root/.zig-cache" -mindepth 1 -maxdepth 1 ! -name tmp -print -quit 2>/dev/null)"
        if [ -n "$leftover" ]; then
            printf '%s\n' ".zig-cache"
        fi
    fi
    return 0
}

# The compiler this tree built, unless ZIG_CO_ZIG names another one (a cross build, a stock binary).
zig_co_zig() {
    printf '%s' "${ZIG_CO_ZIG:-$PROJ_ROOT/zig}"
}

# zig_co_run_dir <suite> [log_root]
#
# Create this run's directory, work/log/run-<suite>-<stamp>/ (or under ZIG_CO_RUN_ROOT, which is how
# a gate keeps its runs out of the shared log), and repoint the newest-run symlink. Sets RUN_STAMP
# and RUN_DIR; the files inside are the caller's to name, since runs differ in what they produce.
# Retention is by count, not age: a directory's mtime refreshes on every write, so an age rule would
# let a continuous series of runs stay forever fresh.
zig_co_run_dir() {
    local suite="$1" log_root="${2:-$LOG_ROOT}" run_root
    RUN_STAMP="$(date +%m%d-%H%M%S)"
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    mkdir -p "$run_root"
    RUN_DIR="$run_root/run-${suite}-${RUN_STAMP}"
    mkdir -p "$RUN_DIR"
    # The pointer is created in the root the run was created in, and a private root gets its own:
    # ZIG_CO_RUN_ROOT exists to keep a nested run out of the shared tree, and repointing the shared
    # name at it put that name straight back inside the tree the run was kept out of -- after one
    # pool run, work/log/run-gates resolved to a scratch directory under work/tmp, which the tree's
    # own contract calls disposable, and work/log/run-tests resolved to a gate's pin run instead of
    # the matrix it names. One pointer per root also means a nested run stays findable from there.
    ln -sfn "run-${suite}-${RUN_STAMP}" "$run_root/run-${suite}"
}

# zig_co_run_prune <suite> [log_root] [keep]
#
# Keep the newest <keep> runs of this suite, counting the current one. The current run is excluded by
# path rather than relied on to look newest, so a clock adjustment cannot make it a candidate.
#
# The pattern anchors the stamp's leading digits (`MMDD-HHMMSS`) instead of accepting any suffix:
# suite names may be prefixes of one another (`for-iterator` and `for-iterator-reject`), and a bare
# `run-<suite>-*` would let the shorter suite prune the longer suite's runs.
zig_co_run_prune() {
    local suite="$1" log_root="${2:-$LOG_ROOT}" keep="${3:-${ZIG_CO_LOG_KEEP:-1}}" run_root
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    find "$run_root" -maxdepth 1 -name "run-${suite}-[0-9][0-9][0-9][0-9]-[0-9]*" -type d ! -path "$RUN_DIR" \
        -printf '%T@ %p\n' 2>/dev/null |
        sort -rn | tail -n +"$keep" | awk '{print $2}' | xargs -r rm -rf
}

# zig_co_workdir <tool>
#
# This tool's own working directory, work/tmp/<tool>/, emptied and recreated at every run. For a tool
# whose *path* has to stay the same from run to run: `zig build` keys the build runner it compiles on
# the build root, so a fresh directory per run means recompiling it (~15s) every time, while the same
# directory rebuilt from scratch hits. The contents are still disposable -- they are removed at entry
# -- it is only the name that is stable.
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
# A fresh scratch directory for this run, work/tmp/<tool>-<stamp>/, with work/tmp/<tool> pointing at
# it, and the older ones pruned to ZIG_CO_SCRATCH_KEEP (default 1, the previous run). Same shape as
# the log tree on purpose: one directory per run, one symlink to the newest, retention by count --
# so nothing under work/tmp can accumulate without an owner that removes it. Tools never write at
# the top of work/tmp; a directory that appeared there by hand is the hygiene gate's business.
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
# Point TMPDIR inside the project and age out what is older than two hours. zig and LLD default to
# /tmp, a tmpfs, and stage3's large links once filled it. The TTL applies only to transient/, so a
# run directory under work/tmp is never a victim.
zig_co_tmpdir() {
    export TMPDIR="$TMP_ROOT/transient"
    mkdir -p "$TMPDIR"
    find "$TMPDIR" -depth -mindepth 1 -mmin +120 -delete 2>/dev/null || true
}

# zig_co_lock <pid file> <what>
#
# Refuse to start when another run of the same thing is alive, otherwise record this pid. The caller
# removes the file in its own EXIT trap: it usually has other exit work, and one trap per script
# keeps the ordering visible instead of hidden behind an append chain. A pid file left by a hard kill
# still names a dead process, so it is simply replaced.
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
