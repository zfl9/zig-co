#!/bin/bash
# check-duplicate-diagnostics.sh -- one mistake, one error line.
#
# The compiler reports a failure once and lets everything that depended on it fail
# transitively: `error.AnalysisFail` means "already reported", and a caller propagating it must
# not render the message again. Anything that re-derives a validation instead of reading its
# result breaks that, and the symptom is always the same -- the same file, line, column and text
# printed twice in one log.
#
# That is not hypothetical: validating the root task context was re-run by every body that asked
# for the task types, so a `zfn` written in the `on_finish` hook printed its one error twice, once
# from the spawn site and once from the callee's `@yield`. The annotation check tolerated it (an
# unclaimed error line is legitimately possible after a cascade), so nothing failed; the duplicate
# sat in the waterline as `uncovered=1` until D86. This gate pins the invariant directly.
#
# Scope: `error:` lines only. A duplicated `note:` or a repeated `referenced by` frame is normal
# (two paths can point at the same declaration), and the same message at two *different* locations
# is two mistakes, not one repeated.
#
# Usage: ./work/gates.sh invokes this against the reject transcript. Manual use:
#   ./work/tools/gates/check-duplicate-diagnostics.sh [-v] [log-dir]
#   log-dir defaults to work/log/run-reject (the symlink the matrix keeps pointing at its
#   newest run).
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"

VERBOSE=no
if [ "${1:-}" = "-v" ] || [ "${1:-}" = "--verbose" ]; then
    VERBOSE=yes
    shift
fi
LOG_DIR="${1:-$PROJ_ROOT/work/log/run-reject}"
if [ ! -d "$LOG_DIR" ]; then
    echo "no log directory at $LOG_DIR; run ./work/run-reject.sh first" >&2
    exit 2
fi

# Floor: a transcript with no logs, or logs with no error lines, cannot prove anything. The reject
# suite always produces both, so an empty scan means the wrong directory.
shopt -s nullglob
logs=("$LOG_DIR"/t_*.log)
if [ "${#logs[@]}" -eq 0 ]; then
    echo "duplicate diagnostics check: FAIL -- no t_*.log under ${LOG_DIR#"$PROJ_ROOT"/}" >&2
    exit 1
fi

report="$(awk '
    /^[^ ].*:[0-9]+:[0-9]+: error: / { count[FILENAME SUBSEP $0]++ }
    END {
        for (key in count) {
            if (count[key] < 2) continue
            split(key, parts, SUBSEP)
            printf "%s\t%d\t%s\n", parts[1], count[key], parts[2]
        }
    }
' "${logs[@]}" | LC_ALL=C sort)"

total_errors="$(grep -h -c -E '^[^ ].*:[0-9]+:[0-9]+: error: ' "${logs[@]}" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')"
if [ "$VERBOSE" = yes ]; then
    echo "logs=${#logs[@]} error_lines=$total_errors"
fi
if [ "$total_errors" -eq 0 ]; then
    echo "duplicate diagnostics check: FAIL -- ${#logs[@]} log(s) but no error line; wrong directory?" >&2
    exit 1
fi

if [ -n "$report" ]; then
    while IFS=$'\t' read -r log_file times message; do
        echo "DUPLICATE ${log_file#"$LOG_DIR"/} x$times: $message" >&2
    done <<< "$report"
    echo "duplicate diagnostics check: FAIL  duplicate(s)=$(printf '%s\n' "$report" | wc -l) over ${#logs[@]} log(s)" >&2
    exit 1
fi
echo "duplicate diagnostics check: OK  logs=${#logs[@]} error_lines=$total_errors duplicates=0"
