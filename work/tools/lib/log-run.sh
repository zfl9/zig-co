# log-run.sh -- the one implementation of the work/log layout contract (docs/conventions.md §2).
#
# A run owns one directory, work/log/run-<suite>-<stamp>/: transcript and per-case evidence share
# it, so a transcript can never outlive the evidence it names. A symlink work/log/run-<suite>
# points at the newest run of that suite. Callers redirect into $LOG_FILE themselves; this library
# only decides where that is and removes the runs that came before.
#
# Retention is by count, not by age: a directory's mtime refreshes on every write, so an age rule
# would let a continuous series of runs stay forever fresh. Pruning is per suite, because the
# cheap suites run often and one verbose forensic run should not evict them.
#
# Sourced, not executed:
#     source "$SCRIPT_DIR/tools/lib/log-run.sh"
#     zig_co_run_dir   reject "$PROJ_ROOT/work/log"
#     zig_co_run_prune reject "$PROJ_ROOT/work/log"
# ZIG_CO_LOG_KEEP (default 1) is read at prune time, and ZIG_CO_RUN_ROOT (default <log_root>)
# redirects the whole per-run tree, which is how a gate keeps its runs out of the shared log.

# zig_co_run_dir <suite> <log_root>
#
# Creates the run directory and repoints the symlink. Sets RUN_STAMP and RUN_DIR; the transcript
# file inside is the caller's to name (matrix.log, unit.log), since the runs differ in what they
# produce.
# The symlink target is a path relative to <log_root>, not a bare basename: a run under a private
# ZIG_CO_RUN_ROOT (every gate uses one) lives below the log dir, and a basename would leave the
# link dangling. `-n` replaces an existing symlink instead of descending into it.
zig_co_run_dir() {
    local suite="$1" log_root="$2" run_root
    RUN_STAMP="$(date +%m%d-%H%M%S)"
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    mkdir -p "$run_root"
    RUN_DIR="$run_root/run-${suite}-${RUN_STAMP}"
    mkdir -p "$RUN_DIR"
    ln -sfn "$(realpath --relative-to="$log_root" "$RUN_DIR")" "$log_root/run-${suite}"
}

# zig_co_run_prune <suite> <log_root> [keep]
#
# Keeps the newest <keep> run directories of this suite, counting the current one. The current run
# is excluded by path rather than relied on to look newest, so a clock adjustment cannot make it a
# candidate. Only directories match, so the symlink is never a target.
zig_co_run_prune() {
    local suite="$1" log_root="$2" keep="${3:-${ZIG_CO_LOG_KEEP:-1}}" run_root
    run_root="${ZIG_CO_RUN_ROOT:-$log_root}"
    find "$run_root" -maxdepth 1 -name "run-${suite}-*" -type d ! -path "$RUN_DIR" \
         -printf '%T@ %p\n' 2>/dev/null | \
        sort -rn | tail -n +"$keep" | awk '{print $2}' | xargs -r rm -rf
}
