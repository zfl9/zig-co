#!/bin/bash
# gates.sh -- the static and structural gates that judge the tree itself.
#
# Usage: ./work/gates.sh [logdir]        (logdir defaults to work/log/run-reject)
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
# Exit codes: 0 all green; 1 at least one red; 2 no red but something was skipped.
#
# How many gates there are: the number of `gate ` invocation lines, nothing else. The ledger once
# quoted 22 and then 23 while the file held 20, because sub-checks inside one gate script
# (check-section-map.sh runs three) had been counted as gates. Quote the row count:
#     grep -cE '^[[:space:]]*gate ' work/gates.sh
# Each gate's own comment above it says what it catches and what would notice otherwise.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"
# The gates are Python as often as not, and a run would otherwise leave a __pycache__ in every tool
# directory. The bytecode saves milliseconds; the tree reads better without it.
export PYTHONDONTWRITEBYTECODE=1
G="$SCRIPT_DIR/tools/gates"    # one directory per gate: the file name is the gate
run_link="$SCRIPT_DIR/log/run-reject"

case "${1:-}" in
    -h | --help)
        sed -n '2,27p' "$0"
        exit 0
        ;;
    "") ;;
    *)
        run_link="$1"
        if [ ! -d "$run_link" ]; then
            echo "ERROR: no transcript directory at $run_link" >&2
            echo "  run ./work/run-reject.sh first, or pass the run directory to check." >&2
            exit 2
        fi
        ;;
esac
[ -d "$run_link" ] || run_link=""

ran=0
reds=()
skips=()
gate() {
    local name="$1"
    shift
    ran=$((ran + 1))
    "$@" || reds+=("$name")
}
skip() {
    local name
    for name in "$@"; do skips+=("$name"); done
}

if [ -n "$run_link" ]; then
    gate annot "$G/check-reject-annotations.sh" "$run_link"
    # Every other gate here reads structure; this one reads the transcript for a shape that is
    # always a bug: the same error line twice, which means a validation was re-run instead of its
    # result being propagated (work/tools/gates/check-duplicate-diagnostics.sh).
    gate dup "$G/check-duplicate-diagnostics.sh" "$run_link"
    # The annotation check tolerates error lines no annotation covers, because error recovery can
    # cascade after the first failure. That tolerance used to hide the backend pseudo-instruction
    # backstop firing when a body whose AIR still held a pseudo-instruction reached codegen. The pass
    # now fails such a body instead, so a backstop hit is always a bug
    # (work/tools/gates/check-pseudo-residue.sh).
    gate pseudo "$G/check-pseudo-residue.sh" "$run_link"
else
    echo "SKIP annot dup pseudo: no reject transcript at $SCRIPT_DIR/log/run-reject" >&2
    echo "  run ./work/run-reject.sh first; these three read its per-case logs." >&2
    skip annot dup pseudo
fi

# Static check: it reads the guard inventory and the case files, not the transcript, so a
# keyword-filtered run still gets the global answer.
gate guard "$G/check-guard-coverage.sh"
# Static check on a code path no other suite touches: the ZON reader must refuse the z keywords
# instead of hitting an `unreachable`, which used to be reachable through `zig fmt --ast-check`
# on a hand-written .zon (work/tools/gates/check-zon-z-keywords.sh).
gate zon "$G/check-zon-z-keywords.sh"
# The repository root is upstream's tree plus a fixed set of fork entries, and both halves of that
# claim can rot without any test noticing: an upstream entry edited by accident grows the
# divergence ledger silently, and a half-done `-upstream` rename leaves the tree claiming a
# divergence it cannot show. Source-level and static, so a keyword-filtered run still gets the
# global answer (work/tools/gates/check-repo-layout.py).
gate layout python3 "$G/check-repo-layout.py"
# work/log is a cache, and one without a stated shape grows in two directions nothing else notices:
# loose files nobody owns (so nothing deletes them) and run directories kept per suite until that
# suite next runs. Both are silent for weeks and then cost gigabytes, so the shape is asserted
# rather than remembered (work/tools/gates/check-log-hygiene.sh, contract in
# docs/conventions.md section 4.1).
gate log-hygiene "$G/check-log-hygiene.sh"
# Static check on the LLVM verifier, which is the only reader of the finished IR now that the
# liveness gate is retired. A release build compiles `assertions_on` out and no test can tell, so
# the flag and its two `VerifierPass` sites are checked as source shape
# (work/tools/gates/check-ir-verifier.sh).
gate ir-verifier "$G/check-ir-verifier.sh"
# The fork's build-system stance, which no test can see: a stage3 built with every backend passes
# the same suite as the slimmed one, and the mismatched option pair only surfaces in a hand
# invocation (work/tools/gates/check-build-config.sh).
gate build-config "$G/check-build-config.sh"
# The fork's stated default for `zig build` output. Its regression is invisible everywhere else: a
# silent successful build is the upstream shape, so every other gate stays green while the default
# that this fork documents is gone (work/tools/gates/check-build-summary-default.sh).
gate build-summary "$G/check-build-summary-default.sh"
# What `zig cc` and a module mode actually hand Clang. No other check can see it: C compiled at the
# wrong level still links and still passes, so the loss is the level itself and the cached object key
# that cannot tell O1 from O3 (work/tools/gates/check-c-opt-flags.sh).
gate c-opt "$G/check-c-opt-flags.sh"
# That the emitted-body verifier actually rejects things, and names which check did it. A working
# tree exercises only the passing side of it, so nothing else distinguishes a verifier that checks
# from one that returns true (work/tools/gates/check-zverifier-teeth.sh).
gate zverifier "$G/check-zverifier-teeth.sh"
# The navigation map at the top of z_lowering.zig is prose, and it outlived its sections once: it listed
# parts 4 through 8, 11, 12 and 14 with nothing behind them. The numbering is gone, so the map and the
# section banners are checked against each other in order (work/tools/gates/check-section-map.sh).
gate section-map "$G/check-section-map.sh"
# Static check: the borrow-lifetime audit paths the AIR tables against the BodyRef/cursor
# discipline. Source-level, so a filtered run still gets the global
# answer; it is the gate that keeps a body slice from being bound across an append.
gate borrows python3 "$G/check-borrow-lifetimes.py" "$PROJ_ROOT/src/z_lowering.zig"
# The borrow gate above asks whether a slice outlives its storage; this one asks whether a *view*
# is read after an append, which crashed only under -OReleaseFast (a freed buffer that still held
# the right bytes in Debug). It reports 0 today, so it is cheap: it parses one file
# (work/tools/gates/check-air-view-liveness.py).
gate view-liveness python3 "$G/check-air-view-liveness.py"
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
# (work/tools/gates/check-spec-refs.py). That gate has a mirror for the compiler sources:
# check-source-doc-refs.py, right below it.
gate spec-refs python3 "$G/check-spec-refs.py"
# Source-side mirror of the ratchet: a comment in the compiler states the rule instead of naming a
# design doc. D23 swept that shape once and D44 caught two that grew back, so the sweep is a gate
# now. It reads the doc basenames from `docs/`, which upstream files never name, so it stays silent
# on the upstream comments that cite upstream's own documentation
# (work/tools/gates/check-source-doc-refs.py).
gate source-doc-refs python3 "$G/check-source-doc-refs.py"
# Delivery ladder check: it runs the one case whose program reaches all three call-result delivery
# tiers (work/tools/gates/check-delivery-ladder.py) and fails when a tier reports no call result. The tiers
# are an optimization, so dropping one is not a compile error, and only the frame is visible in the
# byte census -- without this gate the stack tier could disappear with every other check green.
gate delivery-ladder python3 "$G/check-delivery-ladder.py"
# Dispatch shape check: the lowered zfn resumes through a switch over dense indexes, and a regression back
# to a computed address would bring an indirect branch and a block address back with it -- which is
# exactly what LLVM refuses to inline (see work/tools/gates/check-dispatch-shape.py). Nothing else notices:
# the program still runs and the frames still report the same bytes, so only the IR says it.
gate dispatch-shape python3 "$G/check-dispatch-shape.py"
# Loop-carried reachability check: the spill set, the pseudo-instruction slot and the alloc demotion
# each keep a value alive through a loop's back edge, and each is silent when it stops firing -- the
# frame grows and every case still passes, which is how the hole they close went unnoticed. The
# existing ladder gate cannot cover this: it reads the cases' own stdout, and these rules only report
# in the pass log (work/tools/gates/check-carrier-reach.py).
gate carrier-reach python3 "$G/check-carrier-reach.py"
# Operand audit: the walk's operand answer decides promotion, liveness and spill, and the audit
# compares it against the upstream printer's own per-tag enumeration. It is opt-in, so a switch that
# stopped being honoured reads as a clean audit with every counter zero -- which is why this gate
# fails on a pin that produced no audit completion as well as on any reported disagreement
# (work/tools/gates/check-operand-audit.py).
gate operand-audit python3 "$G/check-operand-audit.py"
# AIR payload window: the reference scans may only read the bytes the tag's own `Air.Inst.Data`
# member occupies, because the bytes outside it belong to another instruction and a leftover there
# decoded as a live reference once. The window table is generated from Air.zig's tag docs, so this
# gate re-derives it and demands agreement with the operand walk as well
# (work/tools/gates/check-air-data-lockstep.py).
gate air-data python3 "$G/check-air-data-lockstep.py"
# Operand walk lockstep: our visit()/extra() must read the same members and extra words
# upstream liveness reads, skips must be empty on both sides, and abstains exactly listed.
# Faults on any side fail loudly (work/tools/gates/check-walk-lockstep.py).
gate walk python3 "$G/check-walk-lockstep.py"
# Body container lockstep: `assertChildren` (what the order check walks into) and `emitBody` (what
# the emitter expands) enumerate the same set from two ends five thousand lines apart, and their
# two failures are not symmetric. A container the emitter expands but the order check does not walk
# into only weakens the check, and nothing says so; the other direction drops a body's instructions
# and fails the emitted-body walk loudly. The same set is what makes the switch arms special-cased
# in exactly the two walks that need it (work/tools/gates/check-body-container-lockstep.py).
gate body-containers python3 "$G/check-body-container-lockstep.py"
# Tag placement: `emitBody`'s arms and the tag tables above it, both ways. Every tag the pass says it
# will not keep in a register must be answered by an arm; and every arm must have a reason -- the tag
# is a container, is not a register value, or the decision is per instruction and is recorded in the
# check's exception list. Without the first, the fallback carries the instruction verbatim to the
# backend; a fork pseudo-instruction arriving unexpanded is the shape that catches. Without the
# second, an arm is a decision nobody wrote down (work/tools/gates/check-tag-placement.py).
gate tag-placement python3 "$G/check-tag-placement.py"
# Terminator arms: `genBody` returns the moment a terminator is emitted, while the pass plants
# `z_label` work behind terminators -- so an arm that returns without asking leaves the pass's
# followers unemitted. The body still compiles and the label block is simply never filled, which is
# the quiet shape this gate exists for. Eleven arms consult the check and three skip it on purpose
# (each says why beside the arm); a new no-return arm compiles fine in either half, so the split is
# counted rather than reviewed (work/tools/gates/check-terminator-arms.py).
gate terminator-arms python3 "$G/check-terminator-arms.py"
# Source-index gate: the bridge is tested against its baseline fixture, which pins the JSON shape
# the two lockstep gates above read (work/tools/gates/check-source-ast-bridge.sh, which runs
# work/tools/source-ast/run.sh test under the bridge's own Zig version guard).
gate source-ast "$G/check-source-ast-bridge.sh"

red=${#reds[@]}
skip=${#skips[@]}
pass=$((ran - red))
total=$((ran + skip))
# Accounting invariant: every `gate` line in this file was either run or skipped. A mismatch means
# a gate is unreachable (left inside a branch that no longer runs) and would have counted as green
# by never appearing.
declared=$(grep -cE '^[[:space:]]*gate ' "${BASH_SOURCE[0]}")
if [ "$total" -ne "$declared" ]; then
    echo "GATES-ACCOUNTING-ERROR: ${total} gate(s) accounted for, ${declared} declared in $0"
    exit 1
fi

[ "$red" -gt 0 ] && echo "red: ${reds[*]}"
echo "==== gates summary ===="
echo "pass=${pass} red=${red} skip=${skip} (total=${total})"
if [ "$red" -gt 0 ]; then
    exit 1
fi
if [ "$skip" -gt 0 ]; then
    echo "incomplete: ${skips[*]} could not run; see the SKIP line above"
    exit 2
fi
exit 0
