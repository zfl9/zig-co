#!/bin/bash
# check-reject-annotations.sh -- verify that every `// error:` and `// note:` annotation of a
# tests-reject/ case is actually produced by the compiler for that case.
#
# Usage: ./work/gates.sh invokes this automatically; manual use is
#   ./work/tools/gates/check-reject-annotations.sh [-v|--verbose] [log-dir]
#   log-dir defaults to work/log/run-reject (the symlink the matrix keeps pointing at its
#   newest run), falling back to the newest work/log/run-reject-* directory. Iteration is
#   driven by the per-case logs actually present in log-dir, so a keyword-filtered matrix run
#   checks exactly the subset it ran. -v also lists the error lines no annotation covers.
#
# Annotation grammar: any number of column-0 lines `// error: <text>` (required) and
# `// note: <text>` (optional), in any order -- the matrix prints the first error, files usually
# document the first one, and a case with several meaningful messages documents all of them. Each
# annotation must be matched by a *distinct* line of its own kind in that case's compile log: one
# log line can never satisfy two annotations (duplicate-match guard against a single broad message
# covering accidental duplicates). Notes are annotated where the note is the point: the wording the
# diagnostic adds is as much a contract as the message, and nothing else would notice it going away.
#
# Error lines that no annotation covers are reported as a count (and listed with -v) but are
# not failures: several cases legitimately produce cascades after the first failure (a
# diagnostic that follows from the first error). Those must not be pinned as if they were
# guard messages. A cascade that is itself a bug indicator is guarded separately instead:
# the backend z instruction backstop has its own gate (check-z-unlowered.sh).
#
# Verdicts per case:
#   OK        every annotation matched a distinct line of its kind (listed only with -v)
#   MISMATCH  some annotation had no unused line to match (stale wording, or a subject the
#             compiler no longer rejects); printed, exit status 1
#   NOANN     the case carries no `// error:` annotation at all; printed, exit status 1
#   NOFILE    a log exists but its case file is gone; printed, exit status 1 -- a transcript from
#             before a rename, or a case removed without rerunning the matrix. Informational-only
#             would let a stale transcript read as a clean sweep over zero cases, and the gate-teeth
#             sweep would then be armed with a log whose case no longer exists.
#
# Output: one line per failure plus a single closing line (matched/total per kind), so a caller
# can tail the log and still see the matrix summary above it (the matrix prints its own summary
# before this check runs). -v adds the header, the per-case OK lines and the uncovered error lines.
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

# Diagnostic lines of one kind, message part only (the file:line:col prefix is dropped so the
# annotation is compared against the text the compiler printed). The prefix is required, not just
# stripped: without it any column-0 line that happens to contain the kind word counts as a
# diagnostic, and an echoed source line carrying a fixture's own `// error:` annotation would
# satisfy an annotation no diagnostic ever printed.
kind_lines_of() {
    grep -E "^[^ ]+:[0-9]+:[0-9]+: ${2}:" "$1" 2>/dev/null | sed 's/^[^ ]*:[0-9]*:[0-9]*: //' | tr -d '\r'
}
# Column-0 `// <kind>:` annotation lines in file order, as "<lineno><TAB><text>".
kind_annotations_of() {
    grep -n "^// ${2}:" "$1" | sed "s|^\([0-9]*\):// ${2}: *|\1\t|"
}

# Distinct assignment, one kind at a time: each annotation claims the first still-unused line of
# its kind containing it, so a repeated annotation cannot be satisfied by borrowing the same line
# twice. Both kinds run through here because a note is a second sentence the diagnostic prints, and
# without an annotation to claim it nothing would notice a note going away.
# Usage: match_kind <kind> <case> <annotations-array> <lines-array>; results in M_MATCHED, M_BAD,
# M_UNCOVERED, and failures are printed here.
match_kind() {
    local kind="$1" name="$2" ann_ref="$3" line_ref="$4"
    local -n anns="$ann_ref" lines="$line_ref"
    local -a used=()
    local annotation lineno text idx found
    for idx in "${!lines[@]}"; do used[idx]=no; done
    M_MATCHED=0
    M_BAD=no
    for annotation in "${anns[@]}"; do
        lineno="${annotation%%$'\t'*}"
        text="${annotation#*$'\t'}"
        found=-1
        for idx in "${!lines[@]}"; do
            [ "${used[idx]}" = yes ] && continue
            if [[ "${lines[idx]}" == *"$text"* ]]; then
                found=$idx
                break
            fi
        done
        if [ "$found" -ge 0 ]; then
            used[found]=yes
            M_MATCHED=$((M_MATCHED + 1))
        else
            M_BAD=yes
            echo "MISMATCH  $name:$lineno  $kind annotation: $text"
            if [ "${#lines[@]}" -eq 0 ]; then
                echo "          candidate: (log has no $kind line)"
            else
                for idx in "${!lines[@]}"; do
                    [ "${used[idx]}" = yes ] && continue
                    echo "          candidate: ${lines[idx]}"
                done
            fi
        fi
    done
    M_UNCOVERED=0
    for idx in "${!lines[@]}"; do
        if [ "${used[idx]}" = no ]; then
            M_UNCOVERED=$((M_UNCOVERED + 1))
            if [ "$VERBOSE" = yes ] && [ "$kind" = error ]; then
                echo "          uncovered: ${lines[idx]}"
            fi
        fi
    done
}

cases=0
err_total=0
err_matched_total=0
note_total=0
note_matched_total=0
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
        echo "NOFILE    $name (no $file; the transcript predates a rename -- rerun ./work/run-reject.sh)"
        nofile_cases=$((nofile_cases + 1))
        continue
    fi
    mapfile -t error_anns < <(kind_annotations_of "$file" error)
    mapfile -t note_anns < <(kind_annotations_of "$file" note)
    mapfile -t errors < <(kind_lines_of "$log" error)
    mapfile -t notes < <(kind_lines_of "$log" note)
    cases=$((cases + 1))
    if [ "${#error_anns[@]}" -eq 0 ]; then
        echo "NOANN     $name (no '// error:' annotation)"
        noann_cases=$((noann_cases + 1))
        continue
    fi

    case_bad=no
    match_kind error "$name" error_anns errors
    err_matched=$M_MATCHED
    err_uncovered=$M_UNCOVERED
    [ "$M_BAD" = yes ] && case_bad=yes
    match_kind note "$name" note_anns notes
    note_matched=$M_MATCHED
    [ "$M_BAD" = yes ] && case_bad=yes

    err_total=$((err_total + ${#error_anns[@]}))
    note_total=$((note_total + ${#note_anns[@]}))
    err_matched_total=$((err_matched_total + err_matched))
    note_matched_total=$((note_matched_total + note_matched))
    uncovered_total=$((uncovered_total + err_uncovered))

    if [ "$case_bad" = yes ]; then
        mismatched_cases=$((mismatched_cases + 1))
    elif [ "$VERBOSE" = yes ]; then
        note=""
        if [ "$err_uncovered" -gt 0 ]; then
            note="  (uncovered error lines=$err_uncovered)"
        fi
        printf 'OK        %s  (errors=%d, notes=%d, log_errors=%d)%s\n' \
            "$name" "${#error_anns[@]}" "${#note_anns[@]}" "${#errors[@]}" "$note"
    fi
done

verdict=OK
if [ "$mismatched_cases" -ne 0 ] || [ "$noann_cases" -ne 0 ] || [ "$nofile_cases" -ne 0 ]; then
    verdict=FAIL
fi
printf 'annotation check: %s  cases=%d errors=%d/%d notes=%d/%d uncovered=%d' \
    "$verdict" "$cases" "$err_matched_total" "$err_total" "$note_matched_total" "$note_total" "$uncovered_total"
printf ' mismatch=%d noann=%d nofile=%d (logs: %s)\n' \
    "$mismatched_cases" "$noann_cases" "$nofile_cases" "$LOG_DIR"
if [ "$verdict" = FAIL ]; then
    exit 1
fi
