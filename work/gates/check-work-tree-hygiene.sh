#!/bin/bash
# check-work-tree-hygiene.sh -- enforce the work/log, work/tmp, work/cache and source hygiene
# contracts (docs/conventions.md sections 1, 4.1 and 4.2).
#
# Checks allowed top-level shapes and retention on work/log, allowed directories and caps on
# work/tmp, configured groups and budgets on work/cache, absence of __pycache__/.pyc under work/,
# and executable mode 755/644 by shebang. Suite and gate names come from the scripts; budgets from
# lib/dir.sh.

set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/dir.sh
source "$SCRIPT_DIR/../lib/dir.sh"
WORK="${1:-$PROJ_ROOT/work}"
LOG="$WORK/log"
TMP="$WORK/tmp"
CACHE="$WORK/cache"
KEEP="${ZIG_CO_LOG_KEEP:-1}"
SCRATCH_TOTAL_MB="${ZIG_CO_SCRATCH_TOTAL_MB:-2048}"
SCRATCH_HAND_MB="${ZIG_CO_SCRATCH_HAND_MB:-1024}"

for tree in "$LOG" "$TMP" "$CACHE"; do
    [ -d "$tree" ] || { echo "work tree FAIL: no $tree (run an entry point first)" >&2; exit 2; }
done

bad=0
fail() {
    echo "work tree FAIL: $*" >&2
    bad=1
}

# The suite names the tree may contain: every literal `zig_co_run_dir <name>` call, every suite the
# entry points export a directory for, and the two names that come from their own scripts. Derived
# rather than listed, because the list's only job is to notice a rename that left its orphans behind.
known_suites() {
    {
        grep -rhoE 'zig_co_run_dir [A-Za-z0-9_-]+' "$PROJ_ROOT/work" --include='*.sh' 2>/dev/null |
            awk '{print $2}'
        # tests -> tests, tests-reject -> reject, tests-probe -> probe: the engine's rule.
        # A nested corpus keeps its own component.
        grep -rhoE 'ZIG_CO_SUITE_DIR="[A-Za-z0-9_./-]+"' "$PROJ_ROOT/work" --include='*.sh' 2>/dev/null |
            sed -e 's/.*="//' -e 's/"$//' -e 's|.*/||' -e 's/^tests-//'
    } | sort -u
}
known_gates() {
    grep -oE '^[[:space:]]*gate [A-Za-z0-9_-]+' "$PROJ_ROOT/work/gates.sh" 2>/dev/null | awk '{print $2}' | sort -u
}

declare -A suites=()
builds=0
shopt -s nullglob dotglob
for path in "$LOG"/*; do
    name="${path##*/}"
    case "$name" in
        .gitkeep | .gitkeep | build.log) continue ;;
        *-stamp | *.pid) continue ;;   # live state: cache stamps and a run lock
        build-*.log)
            builds=$((builds + 1))
            continue
            ;;
        gate-*)
            [ -d "$path" ] || { fail "work/log/$name: a gate root that is not a directory"; continue; }
            continue
            ;;
    esac
    if [ -L "$path" ]; then
        case "$name" in
            run-*) ;;
            *) fail "work/log/$name: a symlink that is not a run-<suite> pointer"; continue ;;
        esac
        # A pointer is created in the same root as the run it names (lib/dir.sh), so it must name a
        # directory of its own suite that still exists. A pointer whose target is gone cannot be
        # followed at all, and one that names another suite reads as a green number for the wrong
        # thing -- both were real when the engine repointed the shared name at private roots.
        [ -d "$path" ] || { fail "work/log/$name: dangling; its run directory is gone"; continue; }
        case "$(readlink -f "$path")" in
            */"$name"-[0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]) ;;
            *) fail "work/log/$name: points at $(readlink "$path"), which is not a run of this suite" ;;
        esac
        continue
    fi
    if [ -d "$path" ]; then
        case "$name" in
            run-*-[0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]*)
                suite="${name%-*-*}"
                suites[$suite]=$(( ${suites[$suite]:-0} + 1 ))
                ls "$path"/*.log >/dev/null 2>&1 ||
                    fail "work/log/$name: no *.log transcript inside (an empty run directory is not evidence)"
                ;;
            *)
                fail "work/log/$name: a directory that is not run-<suite>-<stamp>; hand-run traces belong in scratch/"
                ;;
        esac
        continue
    fi
    fail "work/log/$name: a loose file at the top level; hand-run traces belong in scratch/"
done

for suite in "${!suites[@]}"; do
    limit="$KEEP"
    [ "$suite" = "run-cross-targets" ] && limit=2
    if [ "${suites[$suite]}" -gt "$limit" ]; then
        fail "work/log/$suite: ${suites[$suite]} run directories kept, the contract says $limit" \
            "(prune by running that suite again)"
    fi
done
if [ "$builds" -gt 1 ]; then
    fail "work/log: $builds build logs kept, the contract says 1 (build.sh prunes its own)"
fi

# Closed sets: a name the tree may contain must still be a name something writes.
suites_known="$(known_suites)"
for suite in "${!suites[@]}"; do
    printf '%s\n' "$suites_known" | grep -qx -- "${suite#run-}" ||
        fail "work/log/$suite: no entry point runs a suite named '${suite#run-}' any more (renamed?)"
done
gates_known="$(known_gates)"
for path in "$LOG"/gate-*; do
    name="${path##*/gate-}"
    printf '%s\n' "$gates_known" | grep -qx -- "$name" ||
        fail "work/log/gate-$name: no gate of that name is declared in work/gates.sh any more"
done

# work/tmp: one directory per run, a symlink to the newest, and the two standing directories.
tmp_size="$(du -sm "$TMP" 2>/dev/null | cut -f1)"
if [ "${tmp_size:-0}" -gt "$SCRATCH_TOTAL_MB" ]; then
    fail "work/tmp: ${tmp_size}M, the contract allows ${SCRATCH_TOTAL_MB}M (scratch is not an archive)"
fi
if [ -d "$TMP/scratch" ]; then
    hand_size="$(du -sm "$TMP/scratch" 2>/dev/null | cut -f1)"
    if [ "${hand_size:-0}" -gt "$SCRATCH_HAND_MB" ]; then
        fail "work/tmp/scratch: ${hand_size}M, hand-run leftovers are capped at ${SCRATCH_HAND_MB}M"
    fi
fi
declare -A tools=()
# Tools whose path must stay stable across runs (a build root) ask lib/dir.sh for a fixed name instead
# of a stamped one; the set is derived from those calls, so a leftover directory from anything else
# still fails.
declare -A stable=()
while IFS= read -r name; do stable[$name]=1; done < <(
    grep -rhoE 'zig_co_workdir [A-Za-z0-9_.-]+' "$PROJ_ROOT/work" --include='*.sh' 2>/dev/null |
        awk '{print $2}' | sort -u
)
for path in "$TMP"/*; do
    name="${path##*/}"
    case "$name" in
        transient | scratch | locks) [ -d "$path" ] || fail "work/tmp/$name: expected a directory"; continue ;;
    esac
    if [ -L "$path" ]; then
        [ -d "$path" ] || { fail "work/tmp/$name: dangling pointer to that tool's newest run"; continue; }
        continue
    fi
    if [ -d "$path" ]; then
        if [ -n "${stable[$name]:-}" ]; then
            continue
        fi
        case "$name" in
            *-[0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9])
                tools[${name%-*-*}]=1
                ;;
            cache | zig-cache | .zig-cache | *-cache)
                fail "work/tmp/$name: compiler caches live in work/cache/{local,global} (hand runs) or" \
                    "work/cache/<role>/{local,global} (scripts, via lib/dir.sh); a cache under work/tmp" \
                    "outlives the temp tree it was put in"
                ;;
            *)
                fail "work/tmp/$name: a directory that is not <tool>-<stamp>; a tool that needs a stable" \
                    "path must ask lib/dir.sh for one, not invent a name"
                ;;
        esac
        continue
    fi
    fail "work/tmp/$name: a loose file at the top level; hand-run leftovers belong in scratch/"
done

# work/cache: the groups from the budget table, and nothing else at the top.
declare -A groups=()
while IFS= read -r group; do groups[$group]=1; done < <(zig_co_cache_groups)
declare -A over=()
for path in "$CACHE"/*; do
    name="${path##*/}"
    [ -d "$path" ] || { fail "work/cache/$name: a loose file at the top level"; continue; }
    [ -n "${groups[$name]:-}" ] ||
        { fail "work/cache/$name: not a cache group (see lib/dir.sh for the tree)"; continue; }
    used="$(du -sm "$path" 2>/dev/null | cut -f1)"
    budget="$(zig_co_cache_budget "$name")"
    over[$name]="${used:-0}/$budget"
    if [ "${used:-0}" -gt "$budget" ]; then
        fail "work/cache/$name: ${used}M over its ${budget}M budget; its owner trims it on the next run"
    fi
done
for group in "${!groups[@]}"; do
    [ -e "$CACHE/$group" ] || over[$group]="0/$(zig_co_cache_budget "$group")"
done

# Bytecode in the work source tree: it is source, and the rule that keeps Python from writing there
# is an export, so its absence is the thing a person would never check by hand.
while IFS= read -r stray; do
    fail "work/$stray: bytecode in the source tree (an entry point ran Python without lib/dir.sh)"
done < <(find "$WORK" -path "$LOG" -prune -o -path "$TMP" -prune -o -path "$CACHE" -prune -o \
            \( -name __pycache__ -o -name '*.pyc' \) -printf '%P\n' 2>/dev/null | sort)

# How each file is used, read off the first two bytes and the mode. Both halves of a mismatch are
# silent until someone types the path: a shebang without the bit fails when run, and the bit without
# a shebang invites a run that cannot work.
while IFS= read -r path; do
    rel="${path#"$WORK"/}"
    if [ "$(head -c 2 "$path")" = '#!' ]; then
        if [ ! -x "$path" ]; then
            fail "$rel: has a shebang but is not executable; a file that is run is mode 755"
        fi
    elif [ -x "$path" ]; then
        fail "$rel: is executable but has no shebang; an imported module is mode 644"
    fi
done < <(find "$WORK" -path "$LOG" -prune -o -path "$TMP" -prune -o -path "$CACHE" -prune -o \
            \( -name '*.sh' -o -name '*.py' \) -print 2>/dev/null | sort)

# Cache ownership: the default pair is for hand runs, so a script that reaches for it is how two
# unrelated consumers end up on one cache. The clear events are per role (the compiler generation for
# one, a full rebuild for another), and a shared directory makes a stale entry look like a verdict.
# Scanned in the scripts only: the three files that *name* the rule rather than follow it (the tree's
# definition, this check, and the gates-tests fixture that dresses up a rogue script) are exempt.
mapfile -t scripts < <(
    find "$WORK" -path "$LOG" -prune -o -path "$TMP" -prune -o -path "$CACHE" -prune -o \
        \( -name '*.sh' -o -name '*.py' \) -print 2>/dev/null
)
while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    fail "${hit#"$WORK"/}: a script must name its cache role (work/cache/<role>/local); the default" \
        "pair work/cache/{local,global} is for hand-run commands"
done < <(
    grep -nE "cache/local|zig_co_(use_)?cache[[:space:]]+[\"']?local[\"']?([^A-Za-z0-9_/]|$)" "${scripts[@]}" 2>/dev/null |
        grep -vE '^[^:]*/lib/dir\.sh:|^[^:]*/gates/check-work-tree-hygiene\.sh:|^[^:]*/gates-tests\.sh:'
)

if [ "$bad" -ne 0 ]; then
    exit 1
fi
cache_report=""
for group in $(zig_co_cache_groups); do
    cache_report+="$group ${over[$group]}M "
done
echo "work tree OK: log $(ls -A "$LOG" | wc -l) entries (${#suites[@]} suite(s) within $KEEP run(s));" \
    "tmp $(ls -A "$TMP" | wc -l) entries, ${tmp_size}M/${SCRATCH_TOTAL_MB}M;"
echo "  cache:$cache_report"
echo "  sources: no bytecode, modes match the shebang ($(find "$WORK" -path "$LOG" -prune -o \
    -path "$TMP" -prune -o -path "$CACHE" -prune -o \( -name '*.py' -o -name '*.sh' \) -print | wc -l) sources checked)"
