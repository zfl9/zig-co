#!/bin/bash
# check-reject-annotations.sh -- verify that every tests-reject/ case's `// error:`
# annotation actually appears in the compiler's error output.
#
# Usage: ./work/check-reject-annotations.sh [log-dir]
#   log-dir defaults to the newest work/log/run-reject-*/ directory, so run the suite first
#   (./work/run-reject.sh) and then this checker against those logs.
#
# Per-case verdicts:
#   OK(first)  the annotation matches the first error line (the ideal shape)
#   OK(later)  the annotation matches a later error line (the case carries several errors and
#              the annotation documents one of them; acceptable, but the matrix line shows the
#              first one, which is why the count suffix exists)
#   MISMATCH   the annotation matches no error line (stale wording, or a subject the compiler
#              no longer rejects the way the annotation claims); exit status 1
#   MISSING    no log for the case in the log dir (suite not run for it; not a mismatch)
#
# Rationale: the reject cases are the guards' specification, and their rot class (wording
# drift, argument counts changing, subjects that never get reached because another check
# fires first) is invisible to the matrix, which only reports the first error line.
set -o pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CASE_DIR="$ROOT_DIR/tests-reject"

LOG_DIR="${1:-}"
if [ -z "$LOG_DIR" ]; then
    LOG_DIR="$(ls -dt "$ROOT_DIR"/work/log/run-reject-* 2>/dev/null | head -1)"
fi
if [ -z "$LOG_DIR" ] || [ ! -d "$LOG_DIR" ]; then
    echo "no run-reject log directory found; run ./work/run-reject.sh first" >&2
    exit 2
fi

error_lines_of() {
    grep -E '^[^[:space:]%#].*error:' "$1" 2>/dev/null | sed 's/^[^ ]*:[0-9]*:[0-9]*: //' | tr -d '\r'
}

ok_first=0
ok_later=0
mismatch=0
missing=0
echo "=== reject annotation check (logs: $LOG_DIR) ==="
for file in "$CASE_DIR"/*.zig; do
    name="$(basename "$file" .zig)"
    annotation="$(head -1 "$file" | sed 's|^// error: *||')"
    log="$LOG_DIR/t_${name}.c.log"
    if [ ! -f "$log" ]; then
        echo "MISSING   $name (no $log)"
        missing=$((missing + 1))
        continue
    fi
    mapfile -t errors < <(error_lines_of "$log")
    if [ "${#errors[@]}" -eq 0 ]; then
        echo "MISMATCH  $name (log has no error line)"
        mismatch=$((mismatch + 1))
        continue
    fi
    match_first=no
    match_any=no
    if [[ "${errors[0]}" == *"$annotation"* ]]; then
        match_first=yes
    fi
    for line in "${errors[@]}"; do
        if [[ "$line" == *"$annotation"* ]]; then
            match_any=yes
            break
        fi
    done
    if [ "$match_first" = yes ]; then
        echo "OK(first) $name"
        ok_first=$((ok_first + 1))
    elif [ "$match_any" = yes ]; then
        echo "OK(later) $name  (first error: ${errors[0]})"
        ok_later=$((ok_later + 1))
    else
        echo "MISMATCH  $name"
        echo "          annotation: $annotation"
        for line in "${errors[@]}"; do
            echo "          actual:     $line"
        done
        mismatch=$((mismatch + 1))
    fi
done

echo "=== summary: ok(first)=$ok_first ok(later)=$ok_later mismatch=$mismatch missing=$missing ==="
if [ "$mismatch" -ne 0 ]; then
    exit 1
fi
