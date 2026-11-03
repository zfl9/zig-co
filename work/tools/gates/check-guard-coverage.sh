#!/bin/bash
# check-guard-coverage.sh -- list z-dialect guard messages that no tests-reject/ case pins.
#
# Usage: ./work/tools/gates/check-guard-coverage.sh [-v|--verbose] [--allowlist PATH]
#
# `--allowlist` exists so the gate can be pointed at a mutated copy of the file: the pin checks are
# the part most likely to rot, and a check that cannot be seen failing is a check nobody trusts.
#
# Why: check-reject-annotations.sh proves that every annotation matches a real error (fidelity),
# but nothing proves the converse. A guard can exist with no case exercising it, which is how the
# defer-depth gate shipped covering only @yield while zcall -- the other suspending primitive --
# went untested. This tool diffs the guard inventory against the annotations and prints the
# uncovered guards, so coverage holes are found by tooling instead of by memory.
#
# Guard inventory: string literals passed to the failing helpers of the guard files (the AstGen
# syntax gates, the Sema semantic gates, and the lowering pass's own diagnostics), kept when the text
# names a z surface and contains a space, so bare tag spellings like "zcall" are not mistaken for
# messages. A z surface is either a primitive (`zfn`, `zcall`, `@yield`, `@spawn`, `@resume`,
# `@cancel`, `@task`, `@Task`), the context type (`ZTaskContext`), or the declarations the primitives
# read (`std.ztask`): the hook validators report against the field family, and the `@Task()`/
# `DriveStatus` chain reports against the std module, so a vocabulary that only knew primitives
# walked straight past both families. alwaysAssert invariant messages are deliberately out of scope:
# they are internal backstops, not user-facing guards, and no case can reach them by design. The
# lowering pass's `internal` family stays out for the same reason and by a property of its wording:
# an internal note names the check or the read (`could not read this body`, `the emitted body failed
# \`{s}\``), never a construct, so the z-surface filter drops it. An internal note that starts naming
# a construct is a guard that changed audience, and the gate reporting it is the right answer.
#
# Coverage: a guard is covered when some `// error:` annotation contains its text -- the same
# substring relation check-reject-annotations.sh uses, so an annotation may carry extra context.
# The reverse direction counts too when the annotation has substance (20 columns): a case may stop
# pinning where the rendering starts ("... as its second parameter" while the template continues
# ", found '{f}'"), and that annotation prefixes the template's literal head instead of containing
# it. Requiring both directions keeps one short annotation from claiming a family of messages.
# Messages that are intentionally unpinned go into guard-coverage-allowlist.txt, one message per
# line (trailing ` # reason` comments allowed); that file is the only place a gap may be silenced,
# so the allowlist doubles as the record of which guards are knowingly untested. Each entry carries
# a machine-checked pin -- a `tests-reject/` case or a source fact -- and this gate re-checks them
# before honoring the entry, so an allowlisted gap cannot outlive the evidence that justified it.
#
# Output: one GAP line per uncovered guard plus a single closing summary line, so a caller can
# tail the log and still see the summary above it; -v also lists the covered guards. Exit status 1
# when any gap is not allowlisted.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
# This helper lives under work/tools/gates/, three levels below the repository root.
GUARD_SOURCES=(
    "$PROJ_ROOT/lib/std/zig/AstGen.zig"
    "$PROJ_ROOT/src/Sema.zig"
    "$PROJ_ROOT/src/z_lowering.zig"
)
CASE_DIR="$PROJ_ROOT/tests-reject"
POSITIVE_DIR="$PROJ_ROOT/tests"
ALLOWLIST="$SCRIPT_DIR/guard-coverage-allowlist.txt"

VERBOSE=no
while [ "$#" -gt 0 ]; do
    case "$1" in
        -v|--verbose) VERBOSE=yes ;;
        --allowlist)
            shift
            ALLOWLIST="${1:-}"
            if [ -z "$ALLOWLIST" ]; then
                echo "usage: $0 [-v|--verbose] [--allowlist PATH]" >&2
                exit 2
            fi
            ;;
        *) echo "usage: $0 [-v|--verbose] [--allowlist PATH]" >&2; exit 2 ;;
    esac
    shift
done

for src in "${GUARD_SOURCES[@]}"; do
    if [ ! -f "$src" ]; then
        echo "guard source not found: $src" >&2
        exit 2
    fi
done

# Every quoted literal on a failing-helper call line, as "<file>:<line><TAB><message>". The
# helpers are the AstGen gates (failNode/failTok/failOff and their Notes variants) plus Sema's
# fail(); their message is the single quoted argument in practice. The lowering pass reports through
# `errMsg`/`errNote` instead, and its calls lay the arguments out one per line, so there the literal
# is taken from the helper's line and the first following line that carries one. Both scans skip the
# rest of the call, which holds no message.
guard_literals() {
    awk '
        function emit(text, where) {
            rest = text
            while (match(rest, /"[^"]+"/)) {
                msg = substr(rest, RSTART + 1, RLENGTH - 2)
                rest = substr(rest, RSTART + RLENGTH)
                if (index(msg, " ") > 0) print where "\t" msg
            }
        }
        {
            if (pending != 0) {
                if ($0 ~ /"/) { emit(pending_text " " $0, pending_where); pending = 0 }
                next
            }
            if (/\.errMsg\(|\.errNote\(/) {
                if (FILENAME !~ /z_lowering[.]zig$/) next
                if ($0 ~ /"/) emit($0, FILENAME ":" FNR)
                else { pending = FNR; pending_text = $0; pending_where = FILENAME ":" FNR }
                next
            }
            # The unsupported notes are the whole message body for the instruction refusal, and the
            # walk lockstep gate makes this table the decision record for which tags the pass
            # acknowledges as unsupported. They are therefore guards even though no failing helper
            # names them at a call site.
            if (FILENAME ~ /z_lowering[.]zig$/ && /^fn walkUnsupportedNote\(/) { in_notes = 1 }
            if (in_notes) {
                emit($0, FILENAME ":" FNR)
                if ($0 ~ /^}/) in_notes = 0
                next
            }
            if (/failNode\(|failTok\(|failOff\(|failNodeNotes\(|failTokNotes\(|\.fail\(/) {
                if ($0 ~ /"/) emit($0, FILENAME ":" FNR)
                else { pending = FNR; pending_text = $0; pending_where = FILENAME ":" FNR }
            }
        }
    ' "${GUARD_SOURCES[@]}"
}

# z-surface messages only, one line per distinct message (first site wins).
guard_inventory() {
    guard_literals | grep -E $'\t.*(zfn|zcall|z_yield|z_call|z_spawn|z_resume|z_cancel|@yield|@spawn|@resume|@cancel|@task|@Task|ZTaskContext|std[.]ztask)' \
        | LC_ALL=C sort -u -t$'\t' -k2,2
}

allowlisted() {
    [ -f "$ALLOWLIST" ] || return 1
    local msg="$1" line entry
    while IFS= read -r line; do
        entry="${line%% #*}"
        entry="${entry%"${entry##*[![:space:]]}"}"
        [ -z "$entry" ] && continue
        if [ "$entry" = "$msg" ]; then return 0; fi
    done < "$ALLOWLIST"
    return 1
}

# Re-check what every allowlist entry claims. An entry whose reason cannot be run again is an
# entry nobody reviews: the six that prompted this check all named a guard, a promise and nothing
# that could fail. Pin forms are documented in the allowlist itself.
pin_failures=0
pin_count=0
verify_allowlist_pins() {
    [ -f "$ALLOWLIST" ] || return 0
    local line message pins path literal
    while IFS= read -r line; do
        case "$line" in ''|'#'*) continue ;; esac
        message="${line%% #*}"
        pins=0
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            pins=$((pins + 1))
            pin_count=$((pin_count + 1))
            if [ ! -f "$CASE_DIR/$(basename "$path")" ]; then
                echo "allowlist pin: FAIL -- ${path} does not exist (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            elif ! grep -q '^// error:' "$CASE_DIR/$(basename "$path")"; then
                echo "allowlist pin: FAIL -- ${path} carries no '// error:' annotation (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            fi
        done < <(grep -oE 'pin: tests-reject/[A-Za-z0-9_.-]+\.zig' <<< "$line" | sed 's/^pin: //')
        # A positive case can be the pin too: it asserts the invariant the guard is a backstop for,
        # so if the invariant moved the positive case fails first. It has to carry an assertion,
        # otherwise deleting the body would leave the pin looking intact.
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            pins=$((pins + 1))
            pin_count=$((pin_count + 1))
            if [ ! -f "$POSITIVE_DIR/$(basename "$path")" ]; then
                echo "allowlist pin: FAIL -- ${path} does not exist (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            elif ! grep -qE '@panic|expect' "$POSITIVE_DIR/$(basename "$path")"; then
                echo "allowlist pin: FAIL -- ${path} carries no assertion (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            fi
        done < <(grep -oE 'pin: tests/[A-Za-z0-9_.-]+\.zig' <<< "$line" | sed 's/^pin: //')
        while IFS= read -r path; do
            [ -n "$path" ] || continue
            pins=$((pins + 1))
            pin_count=$((pin_count + 1))
            literal=$(sed -E 's/^.*has\("([^"]+)"\).*$/\1/' <<< "$path")
            path=$(sed -E 's/^pin: source:([^ ]+) has.*$/\1/' <<< "$path")
            if [ ! -f "$PROJ_ROOT/$path" ]; then
                echo "allowlist pin: FAIL -- ${path} does not exist (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            elif ! grep -qF -- "$literal" "$PROJ_ROOT/$path"; then
                echo "allowlist pin: FAIL -- ${path} no longer contains '${literal}' (entry: ${message})" >&2
                pin_failures=$((pin_failures + 1))
            fi
        done < <(grep -oE 'pin: source:[^ ]+ has\("[^"]+"\)' <<< "$line")
        if [ "$pins" -eq 0 ]; then
            echo "allowlist pin: FAIL -- no pin for entry: ${message}" >&2
            pin_failures=$((pin_failures + 1))
        fi
    done < "$ALLOWLIST"
}
verify_allowlist_pins

shopt -s nullglob
annotations=()
for case_file in "$CASE_DIR"/*.zig; do
    while IFS= read -r text; do
        annotations+=("$text")
    done < <(grep '^// error:' "$case_file" | sed 's|^// error: *||')
done
if [ "${#annotations[@]}" -eq 0 ]; then
    echo "no '// error:' annotations found under $CASE_DIR" >&2
    exit 2
fi

guards=0
covered=0
gaps=0
silenced=0
if [ "$VERBOSE" = yes ]; then
    echo "=== guard coverage (cases: $CASE_DIR, allowlist: ${ALLOWLIST#"$PROJ_ROOT"/}) ==="
fi
while IFS=$'\t' read -r site msg; do
    guards=$((guards + 1))
    # Format templates carry placeholders ({f}/{s}); compare the literal prefix so an annotation
    # holding the rendered text still counts as coverage. A prefix shorter than 12 columns would
    # match almost anything, so those fall back to the full message.
    probe="$msg"
    case "$probe" in
        *'{'*) probe="${probe%%\{*}" ;;
    esac
    if [ "${#probe}" -lt 12 ]; then probe="$msg"; fi
    hit=no
    for annotation in "${annotations[@]}"; do
        if [[ "$annotation" == *"$probe"* ]]; then
            hit=yes
            break
        fi
    done
    if [ "$hit" = no ] && [ "${#probe}" -ge 20 ]; then
        for annotation in "${annotations[@]}"; do
            if [ "${#annotation}" -ge 20 ] && [[ "$probe" == "$annotation"* ]]; then
                hit=yes
                break
            fi
        done
    fi
    if [ "$hit" = yes ]; then
        covered=$((covered + 1))
        if [ "$VERBOSE" = yes ]; then
            printf 'COVERED   %s  (%s)\n' "$msg" "${site#"$PROJ_ROOT"/}"
        fi
        continue
    fi
    if allowlisted "$msg"; then
        silenced=$((silenced + 1))
        if [ "$VERBOSE" = yes ]; then
            printf 'ALLOWED   %s  (%s)\n' "$msg" "${site#"$PROJ_ROOT"/}"
        fi
        continue
    fi
    gaps=$((gaps + 1))
    printf 'GAP       %s  (%s)\n' "$msg" "${site#"$PROJ_ROOT"/}"
done < <(guard_inventory)

# An empty inventory would report a clean sweep of nothing, which is what a renamed failing helper
# would look like, so treat it as a failure of the scan rather than a verdict.
if [ "$guards" -eq 0 ]; then
    echo "guard coverage: FAIL -- no z-surface guard literals found in the guard sources" >&2
    echo "  the helpers or the z vocabulary changed; update the scan instead of trusting it" >&2
    exit 2
fi

verdict=OK
if [ "$gaps" -ne 0 ] || [ "$pin_failures" -ne 0 ]; then verdict=FAIL; fi
printf 'guard coverage: %s  guards=%d covered=%d gaps=%d allowlisted=%d pins=%d\n' \
    "$verdict" "$guards" "$covered" "$gaps" "$silenced" "$pin_count"
if [ "$gaps" -ne 0 ] || [ "$pin_failures" -ne 0 ]; then
    exit 1
fi
