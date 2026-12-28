#!/bin/bash
# gates.sh -- the static and structural gates that judge the tree itself.
#
# Usage: ./work/gates.sh [-jN] [--only NAME[,NAME...] | --quick | --preflight] [logdir]
#        ./work/gates.sh --list [--quick | --preflight]
#
#   -jN          run N gates at a time (default: a quarter of the cores, 2 to 4; -j1 streams in
#                order, one gate's output at a time)
#   --only NAME  run just these gates for a single-gate iteration
#   --quick      run the cheap source-shape profile for iteration. The default stays full: a quick
#                run is a feedback tool, never the closing verdict, because a gate that never runs
#                on the way out is not a gate
#   --preflight  run the build-time feedback profile, derived from --quick. It holds only gates
#                that source changes can redden before a build and whose fix is meaningful only
#                after rebuilding. The full default remains the closing verdict
#   --list       print the gate names in declaration order, or the selected profile's members
#                with --quick/--preflight
#   logdir       the reject transcript to read (default: work/log/run-reject)
#
# Why this is not one of the run-*.sh wrappers: those run a corpus and report verdicts per case,
# while these judge the tree -- source shape, doc anchors, build configuration, and one class that
# cannot be seen any other way (a regression whose program still runs and still prints the right
# bytes). Keeping them inside run-reject.sh made that script two things at once and mixed two
# verdicts into one exit code, so a red gate and a red case looked identical to anything reading
# the status.
#
# Three of the gates read the reject run's transcript (work/log/run-reject, the symlink the engine
# keeps pointing at its newest run) and need it to exist; a keyword-filtered run checks exactly the
# subset it ran, because the checkers iterate the per-case logs present in that directory. When the
# transcript is absent those three are SKIPPED, everything else still runs, and the exit code is 2:
# running two dozen gates is worth it, but a missing reference is not a passing check.
#
# Verdicts (one summary line at the end, the same discipline the suites use):
#   pass   the gate ran and accepted the tree
#   red    the gate ran and rejected it (each prints its own reason above the summary)
#   skip   the gate could not run: its input is missing (transcript only, today)
# Exit codes: 0 all green; 1 at least one red; 2 nothing red but no verdict either -- a gate was
# skipped for want of its transcript, or the pool never started (another pool owns this run series, or
# flock is missing).
#
# How many gates there are: the number of `gate ` invocation lines, nothing else. Sub-checks inside
# one gate script are not gates. Quote the row count:
#     grep -cE '^[[:space:]]*gate ' work/gates.sh
# Each gate's own comment above it says what it catches and what would notice otherwise.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Directories, cache budgets and the compiler environment come from one implementation; it also
# exports PYTHONDONTWRITEBYTECODE, because the gates are Python as often as not and a run would
# otherwise leave a __pycache__ in every tool directory.
# shellcheck source=lib/dir.sh
source "$SCRIPT_DIR/lib/dir.sh"
G="$SCRIPT_DIR/gates"    # one directory per gate: the file name is the gate
run_link="$LOG_ROOT/run-reject"

# The declared gates, in declaration order, read from this file: one source of truth for what runs,
# what --list prints and what --only may name. A gate reached only through a branch that no longer
# runs is caught by the accounting check at the end, not by this list.
declared_names="$(grep -oE '^[[:space:]]*gate [A-Za-z0-9_-]+' "${BASH_SOURCE[0]}" | awk '{print $2}')"
declared_count="$(printf '%s\n' "$declared_names" | wc -l)"

# The quick profile: cheap source-shape and lockstep gates for iteration. The compile-heavy corpus
# pins stay in the full default, which is still the closing verdict. Every name here must be a
# declared gate, and duplicates would make the accounting count a gate twice.
quick_names=(
    format ast annot dup z-unlowered guard zon layout work-tree case-batches cache-lock ir-verifier
    build-config build-summary unused-decls source-layout test-registration test-scope
    source-set-rebase borrows view-liveness unwrap zir-lockstep spec-refs source-doc-refs import-boundaries
    pub-visibility log-schema failure-origins air-data walk body-containers
    suspension-graph-arms role-coverage tag-placement terminator-arms source-ast source-parsing
)
for name in "${quick_names[@]}"; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: quick profile names undeclared gate '$name'" >&2
        exit 2
    fi
done
if [ "$(printf '%s\n' "${quick_names[@]}" | sort -u | wc -l)" -ne "${#quick_names[@]}" ]; then
    echo "ERROR: quick profile repeats a gate name" >&2
    exit 2
fi

# The preflight profile is build feedback, not a closing verdict. A gate belongs here only when
# a source change this build compiles can turn it red, and fixing the red is meaningful only after
# rebuilding. The excluded gates still run in the default full set; they are wrong here for
# specific reasons rather than for being slow:
#   annot dup z-unlowered -- need the reject transcript, which a build does not produce.
#   guard -- a corpus coverage debt; the fix is a tests-reject case, not a rebuild.
#   source-parsing source-set-rebase source-ast -- instrument calibration, not compiler source.
#   enum-casts -- reads the upstream baseline clone, which a build does not fetch.
#   zon layout case-batches cache-lock build-config build-summary work-tree -- parser fixtures,
#     repository layout, corpus classification and workspace/tool invariants.
# `format` and `ast` are quick members, so this profile derives from one list instead of keeping a
# second long one. A build that must skip preflight skips the whole profile with --no-preflight.
preflight_exclude=(
    annot dup z-unlowered
    guard
    source-parsing source-set-rebase source-ast enum-casts
    zon layout case-batches cache-lock build-config build-summary work-tree
)
preflight_names=()
for name in "${quick_names[@]}"; do
    skip_it=0
    for pick in "${preflight_exclude[@]}"; do
        [ "$pick" = "$name" ] && skip_it=1
    done
    [ "$skip_it" -eq 0 ] && preflight_names+=("$name")
done
for name in "${preflight_names[@]}"; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: preflight profile names undeclared gate '$name'" >&2
        exit 2
    fi
done
if [ "$(printf '%s\n' "${preflight_names[@]}" | sort -u | wc -l)" -ne "${#preflight_names[@]}" ]; then
    echo "ERROR: preflight profile repeats a gate name" >&2
    exit 2
fi

# A small pool on purpose. The expensive gates are themselves parallel (the corpus-pin gates launch
# several compiles), so a wide pool buys seconds and costs contention: measured on 12 cores,
# -j3 is both the fastest and the only setting that stayed green across repeated runs, -j4 and -j6
# traded places with each other and lost verdicts to oversubscription. A quarter of the cores,
# capped at 4, keeps the overlap without filling the machine.
JOBS=$(( $(nproc 2>/dev/null || echo 4) / 4 ))
[ "$JOBS" -lt 2 ] && JOBS=2
[ "$JOBS" -gt 4 ] && JOBS=4
ONLY=()
QUICK=0
PREFLIGHT=0
VERBOSE=""
LIST=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h | --help)
            awk 'NR > 1 { if ($0 == "set -uo pipefail") exit; sub(/^# ?/, ""); print }' "$0"
            exit 0
            ;;
        --list)
            LIST=1
            ;;
        --quick)
            QUICK=1
            ;;
        --preflight)
            PREFLIGHT=1
            ;;
        --only)
            shift
            [ "$#" -gt 0 ] || { echo "ERROR: --only needs a gate name" >&2; exit 2; }
            IFS=, read -ra more <<< "$1"
            ONLY+=("${more[@]}")
            ;;
        --only=*)
            IFS=, read -ra more <<< "${1#--only=}"
            ONLY+=("${more[@]}")
            ;;
        -j)
            shift
            JOBS="${1:-}"
            ;;
        -j*)
            JOBS="${1#-j}"
            ;;
        -v | --verbose)
            VERBOSE=1
            ;;
        -*)
            echo "ERROR: unknown option $1 (see --help)" >&2
            exit 2
            ;;
        *)
            run_link="$1"
            if [ ! -d "$run_link" ]; then
                echo "ERROR: no transcript directory at $run_link" >&2
                echo "  run ./work/run-reject.sh first, or pass the run directory to check." >&2
                exit 2
            fi
            ;;
    esac
    shift
done
case "${JOBS:-}" in
    '' | *[!0-9]*)
        echo "ERROR: -j takes a number, got '${JOBS:-}'" >&2
        exit 2
        ;;
esac
[ "$JOBS" -lt 1 ] && JOBS=1
[ -d "$run_link" ] || run_link=""

if [ "$QUICK" -eq 1 ] && [ "${#ONLY[@]}" -gt 0 ]; then
    echo "ERROR: --quick and --only cannot be combined (see --help)" >&2
    exit 2
fi
if [ "$PREFLIGHT" -eq 1 ] && [ "${#ONLY[@]}" -gt 0 ]; then
    echo "ERROR: --preflight and --only cannot be combined (see --help)" >&2
    exit 2
fi
if [ "$QUICK" -eq 1 ] && [ "$PREFLIGHT" -eq 1 ]; then
    echo "ERROR: --quick and --preflight cannot be combined (see --help)" >&2
    exit 2
fi
if [ -n "$LIST" ]; then
    if [ "$QUICK" -eq 1 ]; then
        printf '%s\n' "${quick_names[@]}"
    elif [ "$PREFLIGHT" -eq 1 ]; then
        printf '%s\n' "${preflight_names[@]}"
    else
        printf '%s\n' "$declared_names"
    fi
    exit 0
fi

# --only names must exist: a typo would otherwise quietly run nothing and report green.
for name in ${ONLY[@]+"${ONLY[@]}"}; do
    if ! printf '%s\n' "$declared_names" | grep -qx -- "$name"; then
        echo "ERROR: no gate named '$name' (see ./work/gates.sh --list)" >&2
        exit 2
    fi
done
selected() {
    local name="$1" pick
    if [ "$PREFLIGHT" -eq 1 ]; then
        for pick in "${preflight_names[@]}"; do
            [ "$pick" = "$name" ] && return 0
        done
        return 1
    fi
    if [ "$QUICK" -eq 1 ]; then
        for pick in "${quick_names[@]}"; do
            [ "$pick" = "$name" ] && return 0
        done
        return 1
    fi
    [ "${#ONLY[@]}" -eq 0 ] && return 0
    for pick in "${ONLY[@]}"; do
        [ "$pick" = "$name" ] && return 0
    done
    return 1
}

# The gates are independent processes writing to their own scratch directories and their own private
# run roots, so they run side by side; the expensive ones take tens of seconds and the cheap ones
# milliseconds, which is what makes a pool worth having. Output goes to one log per gate in a run
# directory (work/log/run-gates-<stamp>/, pruned like every other suite's), and the summary prints one
# line per gate plus the full log of anything red: the logs stay readable in order, and a red gate
# still arrives with its own explanation.
#
# One pool at a time owns that run series, for the same reason one matrix owns its own: the prune
# keeps the newest directory only, so a second pool starting while the first is still writing would
# delete the run under it -- its gate logs and their .meta files -- and the first would report
# missing files instead of verdicts. The lock lives in the run root rather than the log root because
# a gate may start this script again under a private ZIG_CO_RUN_ROOT (cache-isolation runs a nested
# single-gate pool): that pool writes its own series, so it must not refuse against the owner of the
# shared one, and a pid file beside each series' directories is what keeps the two apart.
#
# The lock freezes the second pool; it is not a proof that nothing is writing. A pool signalled
# through this pid alone (one `kill <pid>`, rather than the whole process group) leaves its gates
# running, and SIGKILL cannot be caught at all: those stragglers keep writing into a run directory
# the next pool prunes and into their own local caches. Terminal signals (Ctrl-C, a closed terminal)
# and timeout's default mode reach the process group, which is what takes a pool down as one tree.
RUN_ROOT="${ZIG_CO_RUN_ROOT:-$LOG_ROOT}"
PID_FILE="$RUN_ROOT/run-gates.pid"
zig_co_lock "$PID_FILE" "gates run"
trap 'rm -f "$PID_FILE"' EXIT

# Gates that spawn the compiler keep their caches under work/cache/ (one local per gate, the shared
# stage3 global, and the pool's own inheritance floor). Every group is trimmed here, once, before any
# gate starts, and the mark travels into every process the pool starts: dropping a cache while a gate
# is compiling out of it would fail that gate for a reason that has nothing to do with the tree, and a
# gate that trimmed lazily would do exactly that to a sibling that started earlier.
# A failure here is an environment problem (another run owns the tree, or flock is missing) rather
# than a red gate, and the pool must not start: carrying on would run every gate unserialized, which
# is exactly the state the lock exists to prevent. rc 2 is the runner's own "could not start" code.
#
# The trim comes first, before this run's directory exists: waiting for a cache group held by another
# suite can take minutes, and a pool that waits while already owning a run directory has repointed
# run-gates at an empty one, pruned the last complete evidence, and leaves that empty directory behind
# (which the work-tree gate refuses) when it is interrupted before the first gate writes a log.
zig_co_trim_all || exit 2

zig_co_run_dir gates "$LOG_ROOT"
zig_co_run_prune gates "$LOG_ROOT"

# Every gate inherits these two, so a gate that compiles without declaring a cache of its own (or a
# tool it starts behind its back) still cannot reach ~/.cache/zig. A gate that needs its own local
# directory overrides both with zig_co_use_cache; the inheritance is the floor, not the policy.
zig_co_use_cache gates/runner/local

ran=0
filt=0
declare -a skips=()
declare -A launched=()
declare -A red_flag=()
gate() {
    local name="$1" log t0 t1 rc
    shift
    if ! selected "$name"; then
        filt=$((filt + 1))
        return 0
    fi
    ran=$((ran + 1))
    launched[$name]=1
    log="$RUN_DIR/gate-$name.log"
    # Per-gate wall time, so the cost of the set is a measurement rather than a hunch. EPOCHREALTIME
    # is bash 5; the dot is dropped for integer arithmetic, so the unit is microseconds.
    if [ "$JOBS" -le 1 ]; then
        t0=${EPOCHREALTIME/./}
        rc=0
        "$@" 2>&1 | tee "$log" || rc=${PIPESTATUS[0]}
        [ "$rc" -ne 0 ] && red_flag[$name]=1
        t1=${EPOCHREALTIME/./}
        printf '%s %s\n' "$rc" "$(( (t1 - t0) / 1000 ))" >"$RUN_DIR/gate-$name.meta"
    else
        while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do
            wait -n
        done
        (
            s=${EPOCHREALTIME/./}
            "$@" >"$log" 2>&1
            rc=$?
            e=${EPOCHREALTIME/./}
            printf '%s %s\n' "$rc" "$(( (e - s) / 1000 ))" >"$RUN_DIR/gate-$name.meta"
        ) &
    fi
}
skip() {
    # Only a selected gate counts as skipped: with `--only` the expected total is the selection, and
    # a gate that `--only` never asked for is neither ran nor skipped -- counting it as skipped would
    # trip the accounting invariant on a first run in a tree with no reject transcript yet.
    local name
    for name in "$@"; do
        selected "$name" && skips+=("$name")
    done
}

if [ -n "$run_link" ]; then
    # The annotation gate reads the one expected-rejection corpus, which now covers both z guards
    # and the ordinary-for iterator protocol.
    gate annot python3 "$G/check-reject-annotations.py" "$run_link"
    # Every other gate here reads structure; this one reads the transcript for a shape that is
    # always a bug: the same error line twice, which means a validation was re-run instead of its
    # result being propagated (work/gates/check-duplicate-diagnostics.py).
    gate dup python3 "$G/check-duplicate-diagnostics.py" "$run_link"
    # The annotation check tolerates error lines no annotation covers, because error recovery can
    # cascade after the first failure. That tolerance used to hide the backend z instruction
    # backstop firing when a body whose AIR still held a z instruction reached codegen. The pass
    # now fails such a body instead, so a backstop hit is always a bug
    # (work/gates/check-z-unlowered.sh).
    gate z-unlowered "$G/check-z-unlowered.sh" "$run_link"
else
    echo "SKIP annot dup z-unlowered: no reject transcript at $SCRIPT_DIR/log/run-reject" >&2
    echo "  run ./work/run-reject.sh first; these three read its per-case logs." >&2
    skip annot dup z-unlowered
fi

# Static check: it reads the guard inventory and the case files, not the transcript, so a
# keyword-filtered run still gets the global answer.
gate guard python3 "$G/check-guard-coverage.py"
# Static check on a code path no other suite touches: the ZON reader must refuse the z keywords
# instead of hitting an `unreachable`, which used to be reachable through `zig fmt --ast-check`
# on a hand-written .zon (work/gates/check-zon-z-keywords.sh).
gate zon "$G/check-zon-z-keywords.sh"
# The repository root is upstream's tree plus a fixed set of fork entries, and both halves of that
# claim can rot without any test noticing: an upstream entry edited by accident grows the
# divergence ledger silently, and a half-done `-upstream` rename leaves the tree claiming a
# divergence it cannot show. Source-level and static, so a keyword-filtered run still gets the
# global answer (work/gates/check-repo-layout.py).
gate layout python3 "$G/check-repo-layout.py"
# The three workspace trees -- work/log, work/tmp, work/cache -- hold only what the layout contract
# allows, inside the budgets it sets. All three are disposable and each rots in its own way: loose
# files nobody owns, run directories kept per suite, caches that grow past their budget. One gate
# because one run has to answer "is the workspace in shape", and because a tool that writes its
# cache into the temp tree is the same defect as a cache over budget
# (work/gates/check-work-tree-hygiene.sh, contracts in docs/conventions.md sections 1 and 4).
gate work-tree "$G/check-work-tree-hygiene.sh"
# The tests corpus is still one case per source file, but run-tests.sh compiles compatible cases
# together. The classifier must cover every case exactly once and must not let a generated root
# become tracked source (work/gates/check-case-batches.py).
gate case-batches python3 "$G/check-case-batches.py"
# No compile may reach the host cache, and the two undocumented environment variables that put the
# caches inside the project must still be honoured. Both failures are invisible in a green run: the
# builds work, they just stop being reproducible by directory, and ~/.cache/zig grows back
# (work/gates/check-cache-isolation.sh).
gate cache-isolation "$G/check-cache-isolation.sh"
# The per-group cache lock: a second owner must be refused by name while another process holds the
# group, and a nested owner may only reuse groups its parent already holds. Without the first, two
# runs can `rm -rf` the same global cache; without the second, the gates pool would deadlock on its
# own lock (work/gates/check-cache-lock.sh).
gate cache-lock "$G/check-cache-lock.sh"
# Static check on the LLVM verifier, which is the only reader of the finished IR now that the
# liveness gate is retired. A release build compiles `assertions_on` out and no test can tell, so
# the flag and its two `VerifierPass` sites are checked as source shape
# (work/gates/check-ir-verifier.py).
gate ir-verifier python3 "$G/check-ir-verifier.py"
# The fork's build-system stance, which no test can see: a stage3 built with every backend passes
# the same suite as the slimmed one, and the mismatched option pair only surfaces in a hand
# invocation (work/gates/check-build-config.sh).
gate build-config "$G/check-build-config.sh"
# The fork's stated default for `zig build` output. Its regression is invisible everywhere else: a
# silent successful build is the upstream shape, so every other gate stays green while the default
# that this fork documents is gone (work/gates/check-build-summary-default.sh).
gate build-summary "$G/check-build-summary-default.sh"
# Main-module context and reserved import names: `zig test` uses test_runner as root_mod while
# the tested module is main_mod, so ZContext must still come from main_mod; every module resolves
# `@import("this")` to itself, a module may be named this, and only the `--dep` alias is reserved.
# The gate compiles and runs the zig test and multi-module fixtures, and checks the reserved-alias
# diagnostic (work/gates/check-main-module-context.sh).
gate main-module-context "$G/check-main-module-context.sh"
# Formatting has one judge: a stock formatter rewrites the fork's quoted z keywords into source the
# fork cannot parse. The check covers the compiler sources, the build script, the source bridge and
# the fork's own test corpora; tests-reject/ is out of scope because some cases are intentionally
# unparsable. A pending rewrite is cheaper to fix before a build than after one
# (work/gates/check-format.sh).
gate format "$G/check-format.sh"
# Syntax is all ast-check proves -- type errors still come from the build -- but a broken branch
# otherwise costs a whole build before it is named. The set is the compiler sources plus the source
# bridge, not the deliberately invalid reject corpus (work/gates/check-ast.sh).
gate ast "$G/check-ast.sh"
# The C optimization-level check is an on-demand port check, not a default gate: it runs several
# real compiles to prove the flag and cache-key mapping (work/gates/check-c-opt-flags.sh).
# The emitted-body verifier's four checks are source-level now: the dynamic fault injection that
# used to name them went away with the debug environment switches, so this gate is retired.
# A file-scope declaration no code references is invisible to the compiler and to every functional
# test: it still compiles and its own body still loads. Zig has no package privacy, so a private
# declaration is reachable only from its own file -- the same surplus for a helper, a table, and a
# namespace import, which is why one detector covers all three. It iterates to a fixed point, so a
# declaration named only from another dead declaration is reported as well. `extern` grants no
# visibility of its own -- it only says the symbol is defined elsewhere -- so such a declaration is
# judged like any other name this file must call. `export` is exempt for a different reason: its
# consumer is the linker, so "no name in this file" is not evidence of being unused. That is a
# different question from the `pub-visibility` gate's, which does not exempt `export` and reports a
# `pub export fn` nothing elsewhere names as a surplus `pub`.
gate unused-decls python3 "$G/../tidy-zig-layout.py" --unused-decls
# A typed literal where the declaration already states the type constructs a value and stores it,
# while the anonymous form initializes the declaration's storage field by field; a packed struct's
# field store is one store on the first path and a read-modify-write on the second, and a field
# initializer that reads the destination sees a different value. Both spellings compile and both
# pass every case, so only a source rule keeps the preferred one in place
# (work/tidy-zig-layout.py's `--literal-check`).
gate literal-types python3 "$G/../tidy-zig-layout.py" --literal-check
# The layout normalizer is not a gate by itself: a dry run reports pending rewrites but exits 0.
# --check plans the same rewrites, writes nothing, and exits 1 when any remain
# (work/tidy-zig-layout.py --check).
gate source-layout python3 "$G/../tidy-zig-layout.py" --check
# Test registration: the facade's test block is the only mechanism that puts the internal modules'
# `test` declarations into `test-unit`; an unused file-scope import is never analyzed and the tests
# disappear while every case stays green. The gate derives the internal file set and reads the
# test block's `@import` calls from the source index, so a new module without a registration line is
# red instead of a smaller unit count nobody compares (work/gates/check-test-registration.py).
gate test-registration python3 "$G/check-test-registration.py"
# A registered module still loses a test written inside a container: the facade creates the module's
# root type, never that container's. The source index publishes each test's owner, so this gate
# requires file scope and checks that the root views agree
# (work/gates/check-test-scopes.py).
gate test-scope python3 "$G/check-test-scopes.py"
# `lowering_sources` merges the facade and every internal module into one span-indexed record, and
# it has to know which fields hold spans. A key whitelist is the failure mode: the bridge gained
# `first_param_type_span` and the whitelist kept naming the old fields, so 458 functions carried
# file-local offsets that every reader treated as merged offsets. Nothing failed loudly because no
# consumer happened to read that fact from the merged record. The gate derives the span fields from
# the bridge's own output, so a fact added later is covered the first time it runs
# (work/gates/check-source-set-rebase.py).
gate source-set-rebase python3 "$G/check-source-set-rebase.py"
# Static check: the borrow-lifetime audit paths the AIR tables against the BodyRef/cursor
# discipline. Source-level, so a filtered run still gets the global
# answer; it is the gate that keeps a body slice from being bound across an append.
gate borrows python3 "$G/check-borrow-lifetimes.py" "$PROJ_ROOT/src/z_lowering.zig"
# The borrow gate above asks whether a slice outlives its storage; this one asks whether a *view*
# is read after an append, which crashed only under -OReleaseFast (a freed buffer that still held
# the right bytes in Debug). It reports 0 today, so it is cheap: it parses one file
# (work/gates/check-air-view-liveness.py).
gate view-liveness python3 "$G/check-air-view-liveness.py"
# `.?` and `unreachable` are the same promise -- "this cannot happen" -- and a Release-built
# compiler stops checking either, so the code after the guard runs on freed or uninitialized memory
# instead of panicking. The ban on `unreachable` was written down and the other spelling grew back:
# the count went from 0 to 26 without a red gate. The scan reads the whole pass set with comments and
# literals blanked, exempts `test` declarations through the source index's own spans, and proves the
# exemption still has both halves (tests to skip, code outside) so it cannot silence itself
# (work/gates/check-optional-unwraps.py).
gate unwrap python3 "$G/check-optional-unwraps.py"
# The ZIR payload tables must stay in positional lockstep. The compiler
# build asserts this too, but that costs a full rebuild and says nothing about a candidate patch
# that has not been built yet -- which is exactly the port-diff review case.
gate zir-lockstep python3 "$G/check-zir-data-lockstep.py" "$PROJ_ROOT/lib/std/zig/Zir.zig"
# Docs check: the glossary promises every entry points at a symbol a reader can grep for, and
# refactors rename those silently. Static and cheap, so it rides along with the other gates.
gate glossary python3 "$G/check-glossary-anchors.py"
# Spec reference ratchet: a test comment states the constraint it relies on instead of pointing at
# a section number. The spec numbers its subsections per part, so inside one section "1.1" has
# named the classification rule, the must-contain rule and the mix ban. Sites written before the
# rule are allowlisted and the list only shrinks, so a comment that gains a bare number fails here
# (work/gates/check-spec-refs.py). That gate has a mirror for the compiler sources:
# check-source-doc-refs.py, right below it.
gate spec-refs python3 "$G/check-spec-refs.py"
# Source-side mirror of the ratchet: a comment in the compiler states the rule instead of naming a
# design doc. D23 swept that shape once and D44 caught two that grew back, so the sweep is a gate
# now. It reads the doc basenames from `docs/`, which upstream files never name, so it stays silent
# on the upstream comments that cite upstream's own documentation
# (work/gates/check-source-doc-refs.py).
gate source-doc-refs python3 "$G/check-source-doc-refs.py"
# Module boundary: a fork-owned `foo.zig` is the only public entry to its `foo/` directory. The
# facade pairs come from the upstream baseline rather than a file list, and each import path is read
# from the source index's call facts, so an external import of `foo/*.zig` or an internal file no
# facade can reach is red without hand-maintained names (check-import-boundaries.py).
gate import-boundaries python3 "$G/check-import-boundaries.py"
# Export surface: every `pub` in the lowering pass is named by a file other than its own. Zig has
# no package privacy, so `pub` is the whole contract, and nothing else notices when a private helper
# keeps wearing it -- the program still compiles and every behavioural gate still passes. Functions,
# containers, and file-root `const`/`var` declarations are read from their declaration spans; the
# names come from the source index's expression facts, and the audit is one-sided (a same-named
# member keeps a declaration public), so a red row is a real surplus
# (work/gates/check-pub-visibility.py).
gate pub-visibility python3 "$G/check-pub-visibility.py"
# Placement reachability check: it runs the three cases whose programs reach every placement of each
# delivery -- all three of a call result, both of a container's slot, both of a yield's resume value
# (work/gates/check-placement-reach.py) -- and fails when a placement reports no slot. The
# placements are an optimization, so dropping one is not a compile error, and only the frame is
# visible in the byte counts -- without this gate the stack and direct placements could disappear
# with every other check green.
gate placement-reach python3 "$G/check-placement-reach.py"
# Alloc placement reach check: derived-address reads, drive arguments, atomic operands and switch
# keys are the shapes the on-demand closure decides. A same-segment read stays on the stack, a
# cross-segment or ordinary-call escape moves to the frame, and an atomic value position escapes
# while its pointer operand is a synchronous access. The value assertions in the pins cannot see
# placement, so the counts and the `alloc-escape` attribution are the observable
# (work/gates/check-alloc-placement-reach.py). The gate name states that observable property; there
# is no AllocStorage module (its pointer-flow role lives in PointerFlow/Storage).
gate alloc-placement-reach python3 "$G/check-alloc-placement-reach.py"
# User-load forwarding: one store and two direct loads of a same-segment local can share the first
# load, while a second store, an ordinary call between them, or a derived address keeps both. The
# program's result is the same either way, so only the pin's pre-optimization IR shows the shape;
# the placement event keeps the local on the stack (work/gates/check-alloc-load.py).
gate alloc-load python3 "$G/check-alloc-load.py"
# Dispatch shape check: the lowered zfn resumes through a switch over dense indexes, and a regression back
# to a computed address would bring an indirect branch and a block address back with it -- which is
# exactly what LLVM refuses to inline (see work/gates/check-dispatch-shape.py). Nothing else notices:
# the program still runs and the frames still report the same bytes, so only the IR says it.
gate dispatch-shape python3 "$G/check-dispatch-shape.py"
# Release-mode lowering: the pass's own emitted-body self-check must hold in the AIR shapes the
# matrix never builds. `-fstrip` removes every `dbg_stmt` (Sema skips them in a stripped module) and
# `-OReleaseFast` empties an exhaustive switch's else body, and both shapes once aborted
# `EmittedBody.assertGraphEdges` -- a compiler crash in the user's release build while Debug stayed
# green. The gate compiles one shape per recorded failure
# (work/gates/check-release-lowering.sh).
gate release-lowering "$G/check-release-lowering.sh"
# Mode-scope honesty: a case that declares `// mode-scope: safety-only` is left out of release
# matrices, where the runtime check it pins is not compiled in. The exclusion is invisible by
# construction, so the gate compiles and runs every marked case with `-OReleaseFast`, which must
# compile and RUNFAIL -- a marker whose case starts holding there is stale and must be removed, not
# kept as a skip. The Debug verdict is the matrix's: the directive excludes the case from release
# runs only, so `run-tests` still compiles and runs it. A directive outside tests/ is red because no
# other suite reads it (work/gates/check-mode-scope.py).
gate mode-scope python3 "$G/check-mode-scope.py"
# Direct zcall ABI check: a lowered zfn takes only the hidden triple, so the caller must not reload
# the parameters it stored into the child frame. The backend drops the user-argument positions, so a
# reload is dead weight no case can observe -- only the pre-optimization IR shows the loads
# (work/gates/check-zcall-frame-transfer.py). The callee's own frame loads are the positive
# control that the parameter transfer itself is still through the frame.
gate zcall-frame-transfer python3 "$G/check-zcall-frame-transfer.py"
# Caller pc placement check: the caller records its resume ordinal only when the child yielded.
# A child that finished in this drive leaves the pc unread, and only the pre-optimization IR shows
# whether the store moved to the yielded edge or stayed before the comparison
# (work/gates/check-zcall-pc-store.py).
gate zcall-pc-store python3 "$G/check-zcall-pc-store.py"
# Cancel-guard shape check: a site whose done path is a pure return and has no live plain defer
# skips the `task.canceling` load; every effectful tail, result read and defer site keeps it. Every
# kept guard must carry the synthesized unlikely weights, and the elided/kept split is invisible at
# run time -- the pre-optimization IR is the only evidence
# (work/gates/check-zcall-tail-cancel.py).
gate zcall-tail-cancel python3 "$G/check-zcall-tail-cancel.py"
# ZCall site inline check: a candidate site inlines f's body at the source level, so
# the wrapper's pre-optimization IR has no call to f and f's suspensions become the wrapper's. The
# inline is invisible at run time, and the denied shapes (identity `@as`, post-processing (`+ 0`,
# field, `try`/`catch`/`orelse`), `noinline`, a live plain defer or errdefer, inferred sets, and a
# return type that differs from the callee's UserRet) must keep their call; the IR call edges are the
# only evidence (work/gates/check-zcall-inline.py).
gate zcall-inline python3 "$G/check-zcall-inline.py"
# Parameter-load placement check: a stored user parameter is materialized where its readers run. An
# always-prologue load is the old baseline, not a correctness bug; a per-reader load that lands inside a
# loop turns one load per drive into one per iteration. Both are invisible to the program's result, so the
# pre-optimization IR of its eighteen pins is the only evidence (work/gates/check-param-load.py).
# Parameter passing facts: every multi-valued user parameter is classified `stack` (no reader
# crosses a suspension) or `frame` (a reader crosses one), the two events must agree with the
# crossing they report, and single-valued parameters must produce no event at all
# (work/gates/check-param-crossing.py).
gate param-crossing python3 "$G/check-param-crossing.py"
gate param-stack python3 "$G/check-param-stack.py"
gate param-load python3 "$G/check-param-load.py"
# Block-parameter placement and slot loads: a materialized `z_label(T)` is either read directly or
# parked in a frame slot when a crossing read needs it; the slot is written at the label and read
# back through grouped loads. The per-reader fallback is invisible at run time, so the gate pins the
# placement counts, the load events and the pre-optimization IR's phi/store/load shape
# (work/gates/check-block-param-load.py).
gate block-param-load python3 "$G/check-block-param-load.py"
# Register-value load placement: a register value that crosses a suspension parks itself in a frame
# slot at its definition and is read back through it. The load used to sit at every reader; grouping
# costs no correctness only when no suspend point stands between the anchor and every reader it serves
# (a resumed drive enters at a continuation and skips the load) and when the anchor stays behind the
# definition's own store. Both are invisible to the program's result, so the pre-optimization IR and
# the seven pins' `register-value-load` count lines are the only evidence
# (work/gates/check-register-value-load.py).
gate register-value-load python3 "$G/check-register-value-load.py"
# Resume-value load placement: a `@yield` resume value reads either the `.resuming` payload (direct
# gear) or the frame slot the continuation saved (frame gear), and the load used to sit at every
# reader. One load at the earliest anchor that reaches its readers (the same body, a dominating block,
# or an ancestor body) serves them, and the two arms of an `if` with no parent reader keep one load
# each; a cycle container's preheader serves a group that repeats inside one drive. Both gears report
# `resume-value-load`; only the pre-optimization IR says where the load sits
# (work/gates/check-resume-value-load.py).
gate resume-value-load python3 "$G/check-resume-value-load.py"
# Call-result load placement: the callee writes the result through the pointer the call hands it, and
# every reader used to read it back with its own load. The write is behind the call site's
# continuation, so the earliest anchor that reaches its readers serves them (the same body, a block it
# dominates, or an ancestor body), a cycle preheader serves a group that repeats inside one drive, and
# the two arms of an `if` with no parent reader keep one load each; a framed result's reads are grouped
# like a spilled value's, while the `.direct` gear keeps its loads inside the body because a re-entry
# rewrites the dispatch slot. Only the pre-optimization IR says where the load sits
# (work/gates/check-call-result-load.py).
gate call-result-load python3 "$G/check-call-result-load.py"
# Hidden-parameter ABI attributes: the erased `*anyopaque` triple cannot carry the alignment and
# extent the pass proved for the head, the frame and the result, so the backend restates them from the
# registered types. Losing that restatement is silent -- the program runs and the frames keep their
# bytes -- and only the pre-optimization signature says it (work/gates/check-zfn-abi-attrs.py).
gate zfn-abi-attrs python3 "$G/check-zfn-abi-attrs.py"
# The two pre-optimization IR pins for behaviour that no program result can witness. Branch hints:
# the prongs a `@branchHint` asked for survive the flattening as weights, the cold prong's marker
# becomes an edge weight on a shared label, a lowered `try` matches its ordinary counterpart, and the
# payload read stands on the success arm (work/gates/check-branch-hint.py). Debug records: the
# lowered zfn's user parameters, frame-slot locals and hidden triple are named and homed, a source
# collision suffixes the hidden group (work/gates/check-zfn-debug-info.py), and the two modes that
# strip the records carry none of it (work/gates/check-zfn-debug-info-strip.py). Both were hand
# tools while their shapes were settling; a gate that never runs at closeout cannot catch a
# regression, so they join the default set. The record halves are two gates because each pays for
# its own compiles: the positive half needs the three modes that keep records, the strip half the
# two that drop them, and one slot holding five suites in a row is the longest gate in the pool.
gate branch-hints python3 "$G/check-branch-hint.py"
# Flattened branch coverage: an ordinary `cond_br` arm and a `try` error body get a fuzz counter
# and PC-table entry; the lowering pass flattens both into `z_cond_br` targets, so the source
# coverage points must reach the target `z_label` entries or a `-ffuzz` zfn silently loses branch
# coverage. The pre-optimization IR is the only evidence, and `-ffuzz` is the mode under test
# (work/gates/check-zfn-coverage.py).
gate zfn-coverage python3 "$G/check-zfn-coverage.py"
gate zfn-debug-info python3 "$G/check-zfn-debug-info.py"
gate zfn-debug-info-strip python3 "$G/check-zfn-debug-info-strip.py"
# Loop-carried reachability check: the spill set, the z instruction slot and the alloc promotion
# each keep a value alive through a loop's back edge, and each is silent when it stops firing -- the
# frame grows and every case still passes, which is how the hole they close went unnoticed. The
# existing placement gate cannot cover this: it reads the cases' own stdout, and these rules only report
# in the pass log (work/gates/check-live-across-suspend-reach.py).
gate live-across-suspend-reach python3 "$G/check-live-across-suspend-reach.py"
# AIR payload table: the reference scans may only read the bytes the tag's own `Air.Inst.Data`
# member occupies, because the bytes outside it belong to another instruction and a leftover there
# decoded as a live reference once. `InstSchema.rows` is the single tag -> member table and a scan's
# window is that member's size; this gate re-derives the mapping from Air.zig's tag docs and demands
# agreement with the operand walk and with the writer citations that adjudicate the tags Air.zig
# leaves undocumented. It also holds the read side to one decoder: a payload the schema models is
# read through `InstView.payloadAs`, and `air_extra` is indexed only through a window the decode
# proved (work/gates/check-air-data-lockstep.py).
gate air-data python3 "$G/check-air-data-lockstep.py"
# Operand walk lockstep: the `InstSchema` form tables the walk decodes through must agree with
# upstream liveness (Data member per tag), with the extra records Air.zig declares (per payload
# form), and with the trailing conventions; a skipped form must read nothing upstream, and the one
# acknowledged over-read (a builtin whose writer leaves the operand slot `.none`) is read out of
# Sema.zig rather than cited (work/gates/check-walk-lockstep.py).
gate walk python3 "$G/check-walk-lockstep.py"
# Body container lockstep: `assertChildren` (what the order check walks into) and `emitBody` (what
# the emitter expands) enumerate the same set from two ends five thousand lines apart, and their
# two failures are not symmetric. A container the emitter expands but the order check does not walk
# into only weakens the check, and nothing says so; the other direction drops a body's instructions
# and fails the emitted-body walk loudly. The same set is what makes the switch arms special-cased
# in exactly the two walks that need it (work/gates/check-body-container-lockstep.py).
gate body-containers python3 "$G/check-body-container-lockstep.py"
# Suspension-graph arms: `SuspensionGraph.build` writes one edge rule per control-flow tag and lets
# every other tag fall through to the next node. The default is right for an arithmetic instruction
# and wrong for anything control flow -- a container that falls through drops its body from the graph,
# a suspend point that falls through loses the cut the criterion is about, a terminator that falls
# through keeps dead code reachable -- and none of the three fails to compile. The gate derives the
# four families from upstream itself: `Liveness.analyzeInst`'s arms already say which instruction owns
# a body, which names a non-child target and which does not continue, and an `analyzeInst` helper the
# gate does not know is red instead of ignored. The derived container set must equal
# `TagSets.body_container`, every tag must appear in exactly one arm, and the graph's arms must be exactly
# (container - lowered try) + branch + terminator + the two suspend tags
# (work/gates/check-suspension-graph-arms.py).
gate suspension-graph-arms python3 "$G/check-suspension-graph-arms.py"
# Role coverage: the operand walk and the two PointerFlow tables answer different questions about
# the same tag set. `OperandWalker.visit` is kept in step with upstream by the `walk` gate, but a tag
# present there and absent from `useRole`/`Flow.classify` falls through to `.escape`: the local is
# promoted into the frame, the program still passes, and nothing moves except a placement count nobody
# diffs per tag. The gate reconciles the gap with `role-coverage-allowlist.txt` in both directions, so
# every upstream tag is a gap until it is taught a role or listed with a reason (the walk decodes
# all of them through the schema forms), and a line whose gap closed is red until it leaves. The gate also compares `useRole`'s `null` arm directly with `Flow.classify`'s
# arms, so a deleted detail arm is red before a corpus reaches the ICE
# (work/gates/check-role-coverage.py).
gate role-coverage python3 "$G/check-role-coverage.py"
# Tag placement: `emitBody`'s arms and the tag tables above it, both ways. Every tag the pass says it
# will not keep in a register must be answered by an arm; and every arm must have a reason -- the tag
# is a container, is not a register value, or the decision is per instruction and is recorded in the
# check's exception list. Without the first, the fallback carries the instruction verbatim to the
# backend; a fork z instruction arriving unexpanded is the shape that catches. Without the
# second, an arm is a decision nobody wrote down (work/gates/check-tag-placement.py).
gate tag-placement python3 "$G/check-tag-placement.py"
# Terminator arms: `genBody` returns the moment a terminator is emitted, while the pass lays the
# flat main body down as terminated blocks followed by the next block's `z_label` -- so an arm that
# returns without asking leaves the following blocks unemitted. The body still compiles and the
# label blocks are simply never filled, which is the quiet shape this gate exists for. Twelve arms
# consult `isFlatMainBody(body)` (which includes the `is_zfn` guard) and three skip it on purpose
# (each says why beside the arm); a new no-return arm compiles fine in either half, so the split is
# counted rather than reviewed (work/gates/check-terminator-arms.py).
gate terminator-arms python3 "$G/check-terminator-arms.py"
# The debug transcript keeps one vocabulary: every `log.*` line starts with a known kebab-case
# event, failure/air-check events put one kebab subject after the colon, and every field key is
# snake_case and declared. It also fails if a `getenv`/`ZIG_CO_*` switch grows back
# (work/gates/check-log-schema.py).
gate log-schema python3 "$G/check-log-schema.py"
# Failure origins: a nested step returns its classified `Failure` and writes the matching
# `failure:` breadcrumb; the body boundary and expansion loops are the only places that keep the
# first cause. When the two halves drift, the log names an origin the diagnostic never learns.
# The gate keeps every origin log inside the failure helpers and every first-cause record at the
# body boundary or expansion loop (work/gates/check-failure-origins.py).
gate failure-origins python3 "$G/check-failure-origins.py"
# Source-index gate: the bridge is tested against its baseline fixture, which pins the JSON shape
# the two lockstep gates above read (work/gates/check-source-ast-bridge.sh, which runs
# work/source-ast/run.sh test under the bridge's own Zig version guard).
gate source-ast "$G/check-source-ast-bridge.sh"
# Source-shape questions must be answered by the index bridge, not by hand-written lexing. A brace
# counter reads the `{` inside a format string, a column-0 `fn` regex never sees the 198 indented
# methods in z_lowering.zig, and `fn f() !u32` and `fn f() error{A}!u32` are different AST shapes.
# None of that reddens a build, so the rule needs a gate
# (work/gates/check-source-parsing.py, docs/conventions.md section 2.2).
gate source-parsing python3 "$G/check-source-parsing.py"
# A chained enum cast is unchecked: it reads one enum's number and reconstructs another. Two
# `enum(u32)` types can share a value by coincidence, and a map keyed by one then answers for the
# other; the compiler still builds a wrong program. Every fork-added chain must say why it is
# same-domain safe, and the scan is diffed against the upstream baseline so upstream's own casts
# are not the fork's debt
# (work/gates/check-enum-casts.py, docs/conventions.md section 7).
gate enum-casts python3 "$G/check-enum-casts.py"
# The teeth sweep is an on-demand tool, not a default gate: it doctors one input per source-reading
# gate and requires the specific red wording (work/gates/sweep.sh).

wait

reds=()
passed=0
times=()
skip=0
for name in $declared_names; do
    if [ -n "${launched[$name]:-}" ]; then
        read -r rc ms <"$RUN_DIR/gate-$name.meta"
        times+=("${ms}ms $name")
        if [ "$rc" -eq 0 ]; then
            passed=$((passed + 1))
            [ -n "$VERBOSE" ] && printf '  pass %-16s %6sms\n' "$name" "$ms"
        else
            reds+=("$name")
            printf '  red  %-16s %6sms\n' "$name" "$ms"
            sed 's/^/    /' "$RUN_DIR/gate-$name.log"
        fi
    fi
done
for name in ${skips[@]+"${skips[@]}"}; do
    skip=$((skip + 1))
done
# Accounting invariant: every declared `gate` line either ran, was skipped, or was excluded by
# --only, --quick or --preflight. A mismatch means a gate is unreachable (left inside a branch that
# no longer runs) and would have counted as green by never appearing. Every selector narrows the
# expected number rather than relaxing the check, so a name that matches nothing is caught too.
expected="$declared_count"
if [ "${#ONLY[@]}" -gt 0 ]; then
    expected="${#ONLY[@]}"
elif [ "$PREFLIGHT" -eq 1 ]; then
    expected="${#preflight_names[@]}"
elif [ "$QUICK" -eq 1 ]; then
    expected="${#quick_names[@]}"
fi
if [ "$((ran + skip))" -ne "$expected" ]; then
    echo "GATES-ACCOUNTING-ERROR: $((ran + skip)) gate(s) accounted for," \
         "$expected expected of $declared_count declared in $0"
    exit 1
fi

red=${#reds[@]}
[ "$red" -gt 0 ] && echo "red: ${reds[*]}"
echo "==== gates summary ===="
[ "$QUICK" -eq 1 ] && echo "profile: quick"
[ "$PREFLIGHT" -eq 1 ] && echo "profile: preflight"
if [ "$filt" -gt 0 ]; then
    echo "pass=${passed} red=${red} skip=${skip} filtered=${filt} (total=${declared_count})"
else
    echo "pass=${passed} red=${red} skip=${skip} (total=${declared_count})"
fi
if [ "${#times[@]}" -gt 0 ]; then
    if [ -n "${ZIG_CO_GATES_TIMING:-}" ]; then
        printf '%s\n' "${times[@]}" | sort -rn
    else
        echo "slowest: $(printf '%s\n' "${times[@]}" | sort -rn | head -4 | paste -sd' ' -)"
    fi
fi
echo "logs: $RUN_DIR"
if [ "$red" -gt 0 ]; then
    exit 1
fi
if [ "$skip" -gt 0 ]; then
    echo "incomplete: ${skips[*]} could not run; see the SKIP line above"
    exit 2
fi
exit 0
