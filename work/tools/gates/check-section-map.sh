#!/bin/bash
# Gate: the navigation map and the section banners are one list, in one order.
#
# Usage: ./work/tools/gates/check-section-map.sh [--file PATH]
#
# The map at the top of `z_lowering.zig` is the only index a reader has, and it is prose, so it drifts
# silently when a section is renamed, split or deleted. It has drifted once already: the numbering
# scheme kept numbers stable so "references" would not move, and the result was a map advertising
# parts 4 through 8, 11, 12 and 14 with nothing behind them. Names replaced the numbers, but a name
# can still be edited in one place and not the other, so the agreement is checked here:
#
#  1. the map lists exactly the banners, in file order (a split or merge has to move both);
#  2. no name repeats (a duplicate makes "the Emitter section" ambiguous);
#  3. every section holds at least one declaration -- a banner promising content that is not there
#     is precisely the shape that started this (D1), and it reads like an empty section rather than
#     a mistake.
#
# `--file` exists so the checks can be pointed at mutated copies, which is how the three failure
# shapes were shown to be caught rather than assumed to be.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
TARGET="$PROJ_ROOT/src/z_lowering.zig"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --file)
            shift
            TARGET="${1:-}"
            if [ -z "$TARGET" ]; then
                echo "usage: $0 [--file PATH]" >&2
                exit 2
            fi
            ;;
        *) echo "usage: $0 [--file PATH]" >&2; exit 2 ;;
    esac
    shift
done

if [ ! -f "$TARGET" ]; then
    echo "section map: cannot run -- $TARGET does not exist" >&2
    exit 2
fi

failures=0
fail() {
    echo "section map: FAIL -- $1" >&2
    failures=$((failures + 1))
}

# Map entries: the indented `//   <name>` lines in the header block. Neither the blank line that
# follows the list nor a fixed line count bounds the scan -- the paragraph above the list wraps onto
# `// ` lines, and a line count is a budget the header eventually spends. The header ends where the
# code begins: the first line that is neither blank nor a `//` comment. That is a property of the
# file, so adding prose to the header cannot silently truncate the list.
header_end=$(awk '/^[[:space:]]*$/ { next } !/^[[:space:]]*\/\// { print NR; exit }' "$TARGET")
if [ -z "$header_end" ]; then
    echo "section map: cannot run -- $TARGET has no code, so the header has no end" >&2
    exit 2
fi
mapfile -t map_lines < <(awk -v end="$header_end" 'NR >= end { exit } /^\/\/   [^ ]/ { print NR }' "$TARGET")
mapfile -t map_names < <(
    awk -v end="$header_end" 'NR >= end { exit } /^\/\/   [^ ]/ { sub(/^\/\/   /, ""); print }' "$TARGET"
)

# Banners, in file order, with their line numbers.
mapfile -t banner_lines < <(grep -n '^// ==== ' "$TARGET" | cut -d: -f1)
mapfile -t banner_names < <(
    grep '^// ==== ' "$TARGET" | sed -e 's#^// ==== ##' -e 's# ====$##'
)

if [ "${#map_names[@]}" -ne "${#banner_names[@]}" ]; then
    fail "the map lists ${#map_names[@]} section(s) but the file has ${#banner_names[@]} banner(s)"
fi

count=${#map_names[@]}
if [ "${#banner_names[@]}" -lt "$count" ]; then count=${#banner_names[@]}; fi
i=0
while [ "$i" -lt "$count" ]; do
    if [ "${map_names[$i]}" != "${banner_names[$i]}" ]; then
        fail "entry $((i + 1)) disagrees: map line ${map_lines[$i]:-?} says '${map_names[$i]}', banner line ${banner_lines[$i]} says '${banner_names[$i]}'"
        break
    fi
    i=$((i + 1))
done

# Duplicate names make a reference like "the Emitter section" ambiguous.
printf '%s\n' "${banner_names[@]}" | sort | uniq -d | while IFS= read -r dup; do
    echo "section map: FAIL -- duplicate section name: $dup" >&2
done
dups=$(printf '%s\n' "${banner_names[@]}" | sort | uniq -d | wc -l)
if [ "$dups" -ne 0 ]; then
    failures=$((failures + dups))
fi

# Every section has to carry a declaration; a bare banner is the empty-section shape. One awk
# pass reports each section and whether it holds a declaration: piping a range into `grep -q`
# instead would report a SIGPIPE on sed (with `pipefail`) as "no declaration", which is how this
# check first lied about eleven sections.
while IFS=$'\t' read -r name has_decl; do
    if [ "$has_decl" != "1" ]; then
        fail "section '$name' holds no declaration"
    fi
done < <(awk '
    /^\/\/ ==== / {
        if (sec != "") print sec "\t" has
        sec = $0
        sub(/^\/\/ ==== /, "", sec)
        sub(/ ====$/, "", sec)
        has = 0
        next
    }
    /^[[:space:]]*(pub )?(fn|const|var) / { if (sec != "") has = 1 }
    END { if (sec != "") print sec "\t" has }
' "$TARGET")

if [ "$failures" -ne 0 ]; then
    echo "section map: FAIL ($failures problem(s))" >&2
    exit 1
fi
echo "section map: OK  sections=${#banner_names[@]}"
