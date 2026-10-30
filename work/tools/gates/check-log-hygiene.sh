#!/bin/bash
# check-log-hygiene.sh -- work/log holds only what the layout contract allows.
#
# The contract (docs/conventions.md section 4.1) exists because a log tree without one grows without
# bound in two ways nothing else notices: loose files written straight into the directory (nobody
# owns them, so nothing ever deletes them) and run directories accumulating per suite (the prune
# only fires when that suite runs again). Both look like "just logs", and both end up 2 GB.
#
# What may sit at the top level, and nothing else:
#   run-<suite>-<stamp>/  one run's products        run-<suite>  symlink to the newest of that suite
#   build-<stamp>.log     build.sh's own log        build.log    symlink to the newest of those
#   gate-<name>/          a gate's private run root, pruned inside by the engine
#   scratch/              hand-run traces           .gitkeep, *-stamp, *.pid, run-cross.lock  (state)
#
# Retention is checked against the same numbers the prunes use: ZIG_CO_LOG_KEEP (default 1) per
# suite, 2 for the cross-target matrix (expensive to repeat), 1 build log. A suite that ran with a
# raised keep is a contract violation, not a preference: the log tree is a cache, not an archive.
#
# Usage: check-log-hygiene.sh [log-dir]      (default: work/log; the argument is for the negative
# control, which plants a violation in a scratch tree instead of the real one)
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
LOG="${1:-$ROOT/work/log}"
KEEP="${ZIG_CO_LOG_KEEP:-1}"

if [ ! -d "$LOG" ]; then
    echo "log hygiene FAIL: no $LOG (work/log is gitignored; create it or run an entry point)" >&2
    exit 2
fi

shopt -s nullglob dotglob
bad=0
fail() {
    echo "log hygiene FAIL: $*" >&2
    bad=1
}

declare -A suites=()
builds=0
for path in "$LOG"/*; do
    name="${path##*/}"
    case "$name" in
        .gitkeep | run-cross.lock) continue ;;
        *-stamp | *.pid) continue ;;   # live state: cache stamps and a suite's run lock
        build.log) continue ;;
        build-*.log) builds=$((builds + 1)); continue ;;
        scratch | gate-*) continue ;;
    esac
    if [ -L "$path" ]; then
        case "$name" in
            run-*) ;;
            *) fail "$name: a symlink that is not a run-<suite> pointer"; continue ;;
        esac
        # A pointer may legitimately leave work/log: ZIG_CO_RUN_ROOT exists to put a run on a bigger
        # disk, and the engine still repoints the shared name at it. What must not happen is a pointer
        # whose directory is gone -- then the newest run of that suite cannot be found at all.
        [ -d "$path" ] || { fail "$name: dangling; its run directory is gone"; continue; }
        continue
    fi
    if [ -d "$path" ]; then
        case "$name" in
            run-*-[0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]*)
                suite="${name%-*-*}"
                suites[$suite]=$(( ${suites[$suite]:-0} + 1 ))
                ls "$path"/*.log >/dev/null 2>&1 ||
                    fail "$name: no *.log transcript inside (an empty run directory is not evidence)"
                ;;
            *)
                fail "$name: a directory that is not run-<suite>-<stamp>; hand-run traces belong in scratch/"
                ;;
        esac
        continue
    fi
    fail "$name: a loose file at the top level; hand-run traces belong in scratch/"
done

for suite in "${!suites[@]}"; do
    limit="$KEEP"
    [ "$suite" = "run-cross" ] && limit=2
    if [ "${suites[$suite]}" -gt "$limit" ]; then
        fail "$suite: ${suites[$suite]} run directories kept, the contract says $limit" \
             "(prune by running that suite again)"
    fi
done
if [ "$builds" -gt 1 ]; then
    fail "build logs: $builds kept, the contract says 1 (build.sh prunes its own)"
fi

if [ "$bad" -ne 0 ]; then
    exit 1
fi
echo "log hygiene OK: $(ls -A "$LOG" | wc -l) entries, ${#suites[@]} suite(s) within $KEEP run(s) each"
