#!/bin/bash
# check-reject-annotations.sh -- verify that every `// error:` annotation of a tests-reject/
# case is actually produced by the compiler for that case.
#
# Usage: ./work/gates.sh invokes this automatically; manual use is
#   ./work/tools/gates/check-reject-annotations.sh [-v|--verbose] [log-dir]
#   log-dir defaults to work/log/run-reject (the symlink the matrix keeps pointing at its
#   newest run), falling back to the newest work/log/run-reject-* directory. Iteration is
#   driven by the per-case logs actually present in log-dir, so a keyword-filtered matrix run
#   checks exactly the subset it ran. -v also lists the error lines no annotation covers.
#
# Annotation grammar: any number of column-0 lines `// error: <text>` in the case file (order
# does not matter -- the matrix prints the first error, files usually document the first one,
# and a case with several meaningful errors documents all of them). Each annotation must be
# matched by a *distinct* error line of that case's compile log: one log line can never
# satisfy two annotations (duplicate-match guard against a single broad message covering
# accidental duplicates).
#
# Error lines that no annotation covers are reported as a count (and listed with -v) but are
# not failures: several cases legitimately produce cascades after the first failure (a
# diagnostic that follows from the first error). Those must not be pinned as if they were
# guard messages. A cascade that is itself a bug indicator is guarded separately instead:
# the backend pseudo-instruction backstop has its own gate (check-pseudo-residue.sh).
#
# Verdicts per case:
#   OK        every annotation matched a distinct error line (listed only with -v)
#   MISMATCH  some annotation had no unused error line to match (stale wording, or a subject
#             the compiler no longer rejects); printed, exit status 1
#   NOANN     the case carries no `// error:` annotation at all; printed, exit status 1
#   NOFILE    a log exists but its case file is gone (stale transcript); informational
#
# Output: one line per failure plus a single closing line, so a caller can tail the log and
# still see the matrix summary above it (the matrix prints its own summary before this check
# runs). -v adds the header, the per-case OK lines and the uncovered error lines.
#
# Why: the reject cases are the guards' specification, and their rot class (wording drift,
# argument counts changing, subjects another check now preempts) is invisible to the matrix,
# which only reports the first error line.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
# This helper lives under work/tools/gates/, three levels below the repository root.
CASE_DIR="$PROJ_ROOT/tests-reject"

VERBOSE=no
case "${1:-}" in
    -v|--verbose) VERBOSE=yes; shift ;;
esac
LOG_DIR="${1:-}"
if [ -z "$LOG_DIR" ]; then
    if [ -d "$PROJ_ROOT/work/log/run-reject" ]; then
        LOG_DIR="$PROJ_ROOT/work/log/run-reject"
    else
        LOG_DIR="$(ls -dt "$PROJ_ROOT"/work/log/run-reject-* 2>/dev/null | head -1)"
    fi
fi
if [ -z "$LOG_DIR" ] || [ ! -d "$LOG_DIR" ]; then
    echo "no run-reject log directory found; run ./work/run-reject.sh first" >&2
    exit 2
fi

# Compile errors, message part only (the file:line:col prefix is dropped so the annotation is
# compared against the message text the compiler printed).
error_lines_of() {
    grep -E '^[^[:space:]%#].*error:' "$1" 2>/dev/null | sed 's/^[^ ]*:[0-9]*:[0-9]*: //' | tr -d '\r'
}
# Column-0 `// error:` annotation lines in file order, as "<lineno><TAB><text>".
annotations_of() {
    grep -n '^// error:' "$1" | sed 's|^\([0-9]*\):// error: *|\1\t|'
}

cases=0
ann_total=0
ann_matched=0
mismatched_cases=0
noann_cases=0
nofile_cases=0
uncovered_total=0

if [ "$VERBOSE" = yes ]; then
    echo "=== reject annotation check (logs: $LOG_DIR) ==="
fi
shopt -s nullglob
for log in "$LOG_DIR"/t_*.c.log; do
    name="$(basename "$log" .c.log)"
    name="${name#t_}"
    file="$CASE_DIR/${name}.zig"
    if [ ! -f "$file" ]; then
        echo "NOFILE    $name (no $file)"
        nofile_cases=$((nofile_cases + 1))
        continue
    fi
    mapfile -t annotations < <(annotations_of "$file")
    mapfile -t errors < <(error_lines_of "$log")
    cases=$((cases + 1))
    if [ "${#annotations[@]}" -eq 0 ]; then
        echo "NOANN     $name (no '// error:' annotation)"
        noann_cases=$((noann_cases + 1))
        continue
    fi

    # Distinct assignment: each annotation claims the first still-unused error line containing
    # it, so a repeated annotation cannot be satisfied by borrowing the same log line twice.
    used=()
    for idx in "${!errors[@]}"; do used[idx]=no; done
    case_bad=no
    first_annotation_error_index=-1
    annotation_index=0
    for annotation in "${annotations[@]}"; do
        lineno="${annotation%%$'\t'*}"
        text="${annotation#*$'\t'}"
        ann_total=$((ann_total + 1))
        found=-1
        for idx in "${!errors[@]}"; do
            [ "${used[idx]}" = yes ] && continue
            if [[ "${errors[idx]}" == *"$text"* ]]; then
                found=$idx
                break
            fi
        done
        if [ "$found" -ge 0 ]; then
            used[found]=yes
            ann_matched=$((ann_matched + 1))
            if [ "$annotation_index" -eq 0 ]; then first_annotation_error_index=$found; fi
        else
            case_bad=yes
            echo "MISMATCH  $name:$lineno  annotation: $text"
            if [ "${#errors[@]}" -eq 0 ]; then
                echo "          candidate: (log has no error line)"
            else
                for idx in "${!errors[@]}"; do
                    [ "${used[idx]}" = yes ] && continue
                    echo "          candidate: ${errors[idx]}"
                done
            fi
        fi
        annotation_index=$((annotation_index + 1))
    done

    uncovered=0
    for idx in "${!errors[@]}"; do
        if [ "${used[idx]}" = no ]; then
            uncovered=$((uncovered + 1))
            if [ "$VERBOSE" = yes ]; then
                echo "          uncovered: ${errors[idx]}"
            fi
        fi
    done
    uncovered_total=$((uncovered_total + uncovered))

    if [ "$case_bad" = yes ]; then
        mismatched_cases=$((mismatched_cases + 1))
    elif [ "$VERBOSE" = yes ]; then
        note=""
        if [ "$first_annotation_error_index" -gt 0 ]; then
            note="  (first annotation matched log error #$((first_annotation_error_index + 1)))"
        fi
        printf 'OK        %s  (annotations=%d, log_errors=%d, uncovered=%d)%s\n' \
            "$name" "${#annotations[@]}" "${#errors[@]}" "$uncovered" "$note"
    fi
done

verdict=OK
if [ "$mismatched_cases" -ne 0 ] || [ "$noann_cases" -ne 0 ]; then
    verdict=FAIL
fi
printf 'annotation check: %s  cases=%d annotations=%d matched=%d uncovered=%d' \
    "$verdict" "$cases" "$ann_total" "$ann_matched" "$uncovered_total"
printf ' mismatch=%d noann=%d nofile=%d (logs: %s)\n' \
    "$mismatched_cases" "$noann_cases" "$nofile_cases" "$LOG_DIR"
if [ "$verdict" = FAIL ]; then
    exit 1
fi
