#!/bin/bash
# run-reject.sh -- tests-reject/ expected-rejection matrix (cases must be rejected at
# compile time). Thin suite wrapper over work/run.sh ([-jN] [keyword...]); see that file for
# the verdict vocabulary and scheduling.
#
# The annotation check (work/tools/check-reject-annotations.sh) runs automatically afterwards,
# against the transcript this wrapper just produced (work/log/run-reject, the symlink the
# engine keeps pointing at its newest run). It costs nothing (it only parses logs that are
# already on disk), and wiring it here is what keeps `// error:` annotations from rotting
# unnoticed when nobody remembers to call the checker by hand. A keyword-filtered run checks
# exactly the subset it ran (the checker iterates the per-case logs present in that dir).
#
# The guard coverage check (work/tools/check-guard-coverage.sh) follows it. That one is static
# (source guards vs the pins on disk, no transcript), so it runs for a filtered subset too, and
# it closes the hole the annotation check cannot see: the annotation check proves every pin maps
# to a real error, this one proves every error has a pin.
#
# How many gates there are: the number of lines below that end in `|| status=1`, nothing else.
# The ledger once quoted 22 and then 23 while this file held 20, because sub-checks inside one
# gate script (check-section-map.sh runs three) had been counted as gates. Quote the row count:
#     grep -cE '\|\| status=1$' work/run-reject.sh
# Each gate's own line comment above it says what it catches and what would notice otherwise.
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJ_ROOT="$(dirname "$SCRIPT_DIR")"
export ZIG_CO_SUITE_DIR="tests-reject"
export ZIG_CO_SUITE_MODE="reverse"
"$SCRIPT_DIR/run.sh" "$@"
status=$?
run_link="$SCRIPT_DIR/log/run-reject"
# No blank line before the check: the check prints a single line on success, so the matrix
# summary stays adjacent to it at the end of the log (a `tail` sees both).
if [ -d "$run_link" ]; then
    "$SCRIPT_DIR/tools/check-reject-annotations.sh" "$run_link" || status=1
    # Every other gate here reads structure; this one reads the transcript for a shape that is
    # always a bug: the same error line twice, which means a validation was re-run instead of its
    # result being propagated (work/tools/check-duplicate-diagnostics.sh).
    "$SCRIPT_DIR/tools/check-duplicate-diagnostics.sh" "$run_link" || status=1
else
    echo "annotation check skipped: $run_link not found (no run transcript)" >&2
fi
# The annotation check tolerates error lines no annotation covers, because error recovery can
# cascade after the first failure. That tolerance used to hide the backend pseudo-instruction
# backstop firing when a body whose AIR still held a pseudo-instruction reached codegen. The pass
# now fails such a body instead, so a backstop hit is always a bug (work/tools/check-pseudo-residue.sh).
"$SCRIPT_DIR/tools/check-pseudo-residue.sh" "$run_link" || status=1
# Static check: it reads the guard inventory and the case files, not the transcript, so a
# keyword-filtered run still gets the global answer.
"$SCRIPT_DIR/tools/check-guard-coverage.sh" || status=1

# Static check on a code path no other suite touches: the ZON reader must refuse the z keywords
# instead of hitting an `unreachable`, which used to be reachable through `zig fmt --ast-check`
# on a hand-written .zon (work/tools/check-zon-z-keywords.sh).
"$SCRIPT_DIR/tools/check-zon-z-keywords.sh" || status=1
# The repository root is upstream's tree plus a fixed set of fork entries, and both halves of that
# claim can rot without any test noticing: an upstream entry edited by accident grows the
# divergence ledger silently, and a half-done `-upstream` rename leaves the tree claiming a
# divergence it cannot show. Source-level and static, so a keyword-filtered run still gets the
# global answer (work/tools/check-repo-layout.py).
python3 "$SCRIPT_DIR/tools/check-repo-layout.py" || status=1
# Static check on the LLVM verifier, which is the only reader of the finished IR now that the
# liveness gate is retired. A release build compiles `assertions_on` out and no test can tell, so
# the flag and its two `VerifierPass` sites are checked as source shape
# (work/tools/check-ir-verifier.sh).
"$SCRIPT_DIR/tools/check-ir-verifier.sh" || status=1
# The fork's build-system stance, which no test can see: a stage3 built with every backend passes
# the same suite as the slimmed one, and the mismatched option pair only surfaces in a hand
# invocation (work/tools/check-build-config.sh).
"$SCRIPT_DIR/tools/check-build-config.sh" || status=1
# The fork's stated default for `zig build` output. Its regression is invisible everywhere else: a
# silent successful build is the upstream shape, so every other gate stays green while the default
# that this fork documents is gone (work/tools/check-build-summary-default.sh).
"$SCRIPT_DIR/tools/check-build-summary-default.sh" || status=1
# What `zig cc` and a module mode actually hand Clang. No other check can see it: C compiled at the
# wrong level still links and still passes, so the loss is the level itself and the cached object key
# that cannot tell O1 from O3 (work/tools/check-c-opt-flags.sh).
"$SCRIPT_DIR/tools/check-c-opt-flags.sh" || status=1
# That the emitted-body verifier actually rejects things, and names which check did it. A working
# tree exercises only the passing side of it, so nothing else distinguishes a verifier that checks
# from one that returns true (work/tools/check-zverifier-teeth.sh).
"$SCRIPT_DIR/tools/check-zverifier-teeth.sh" || status=1
# The navigation map at the top of z_lowering.zig is prose, and it outlived its sections once: it listed
# parts 4 through 8, 11, 12 and 14 with nothing behind them. The numbering is gone, so the map and the
# section banners are checked against each other in order (work/tools/check-section-map.sh).
"$SCRIPT_DIR/tools/check-section-map.sh" || status=1
# Static check: the borrow-lifetime audit paths the AIR tables against the BodyRef/cursor
# discipline. Source-level, so a filtered run still gets the global
# answer; it is the gate that keeps a body slice from being bound across an append.
python3 "$SCRIPT_DIR/tools/audit-borrows.py" "$PROJ_ROOT/src/z_lowering.zig" || status=1

# The ZIR payload tables must stay in positional lockstep. The compiler
# build asserts this too, but that costs a full rebuild and says nothing about a candidate patch
# that has not been built yet -- which is exactly the port-diff review case.
python3 "$SCRIPT_DIR/tools/check-zir-data-lockstep.py" "$PROJ_ROOT/lib/std/zig/Zir.zig" || status=1
# Docs check: the glossary promises every entry points at a symbol a reader can grep for, and
# refactors rename those silently. Static and cheap, so it rides along with the other gates.
python3 "$SCRIPT_DIR/tools/check-glossary-anchors.py" || status=1
# Spec reference ratchet: a test comment states the constraint it relies on instead of pointing at
# a section number. The spec numbers its subsections per part, so inside one section "1.1" has
# named the classification rule, the must-contain rule and the mix ban. Sites written before the
# rule are allowlisted and the list only shrinks, so a comment that gains a bare number fails here
# (work/tools/check-spec-refs.py). That gate has a mirror for the compiler sources:
# check-source-doc-refs.py, right below it.
python3 "$SCRIPT_DIR/tools/check-spec-refs.py" || status=1
# Source-side mirror of the ratchet: a comment in the compiler states the rule instead of naming a
# design doc. D23 swept that shape once and D44 caught two that grew back, so the sweep is a gate
# now. It reads the doc basenames from `docs/`, which upstream files never name, so it stays silent
# on the upstream comments that cite upstream's own documentation
# (work/tools/check-source-doc-refs.py).
python3 "$SCRIPT_DIR/tools/check-source-doc-refs.py" || status=1
# Delivery ladder check: it runs the one case whose program reaches all three call-result delivery
# tiers (work/tools/check-delivery-ladder.py) and fails when a tier reports no call result. The tiers
# are an optimization, so dropping one is not a compile error, and only the frame is visible in the
# byte census -- without this gate the stack tier could disappear with every other check green.
python3 "$SCRIPT_DIR/tools/check-delivery-ladder.py" || status=1
# Dispatch shape check: the lowered zfn resumes through a switch over dense indexes, and a regression back
# to a computed address would bring an indirect branch and a block address back with it -- which is
# exactly what LLVM refuses to inline (see work/tools/check-dispatch-shape.py). Nothing else notices:
# the program still runs and the frames still report the same bytes, so only the IR says it.
python3 "$SCRIPT_DIR/tools/check-dispatch-shape.py" || status=1
# Loop-carried reachability check: the spill set, the pseudo-instruction slot and the alloc demotion
# each keep a value alive through a loop's back edge, and each is silent when it stops firing -- the
# frame grows and every case still passes, which is how the hole they close went unnoticed. The
# existing ladder gate cannot cover this: it reads the cases' own stdout, and these rules only report
# in the pass log (work/tools/check-carrier-reach.py).
python3 "$SCRIPT_DIR/tools/check-carrier-reach.py" || status=1
# Operand audit: the walk's operand answer decides promotion, liveness and spill, and the audit
# compares it against the upstream printer's own per-tag enumeration. It is opt-in, so a switch that
# stopped being honoured reads as a clean audit with every counter zero -- which is why this gate
# fails on a pin that produced no audit completion as well as on any reported disagreement
# (work/tools/check-operand-audit.py).
python3 "$SCRIPT_DIR/tools/check-operand-audit.py" || status=1
# AIR payload window: the reference scans may only read the bytes the tag's own `Air.Inst.Data`
# member occupies, because the bytes outside it belong to another instruction and a leftover there
# decoded as a live reference once. The window table is generated from Air.zig's tag docs, so this
# gate re-derives it and demands agreement with the operand walk as well
# (work/tools/check-air-data-lockstep.py).
python3 "$SCRIPT_DIR/tools/check-air-data-lockstep.py" || status=1
# Operand walk lockstep: our visit()/extra() must read the same members and extra words
# upstream liveness reads, skips must be empty on both sides, and abstains exactly listed.
# Faults on any side fail loudly (work/tools/check-walk-lockstep.py).
python3 "$SCRIPT_DIR/tools/check-walk-lockstep.py" || status=1
# Body container lockstep: `assertChildren` (what the order check walks into) and `emitBody` (what
# the emitter expands) enumerate the same set from two ends five thousand lines apart, and their
# two failures are not symmetric. A container the emitter expands but the order check does not walk
# into only weakens the check, and nothing says so; the other direction drops a body's instructions
# and fails the emitted-body walk loudly. The same set is what makes the switch arms special-cased
# in exactly the two walks that need it (work/tools/check-body-container-lockstep.py).
python3 "$SCRIPT_DIR/tools/check-body-container-lockstep.py" || status=1
# Tag placement: `emitBody`'s arms and the tag tables above it, both ways. Every tag the pass says it
# will not keep in a register must be answered by an arm; and every arm must have a reason -- the tag
# is a container, is not a register value, or the decision is per instruction and is recorded in the
# check's exception list. Without the first, the fallback carries the instruction verbatim to the
# backend; a fork pseudo-instruction arriving unexpanded is the shape that catches. Without the
# second, an arm is a decision nobody wrote down (work/tools/check-tag-placement.py).
python3 "$SCRIPT_DIR/tools/check-tag-placement.py" || status=1
# Terminator arms: `genBody` returns the moment a terminator is emitted, while the pass plants
# `z_label` work behind terminators -- so an arm that returns without asking leaves the pass's
# followers unemitted. The body still compiles and the label block is simply never filled, which is
# the quiet shape this gate exists for. Eleven arms consult the check and three skip it on purpose
# (each says why beside the arm); a new no-return arm compiles fine in either half, so the split is
# counted rather than reviewed (work/tools/check-terminator-arms.py).
python3 "$SCRIPT_DIR/tools/check-terminator-arms.py" || status=1
# Source-index tool tests: the baseline fixture is what pins the JSON shape the two lockstep
# gates above read, and nothing else notices a schema change that stays valid JSON -- the
# client checks the fields it consumes, not the ones a change adds, drops or re-spans. The
# tests run through the wrapper, so they share its Zig version guard.
"$SCRIPT_DIR/tools/run-zig-source-ast.sh" test || status=1
exit $status
