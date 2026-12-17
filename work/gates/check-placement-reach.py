#!/usr/bin/env python3
"""Check that every delivery keeps all of its placements reachable, for call results, container slots,
resume values and loop-switch operands.

The emitter places each call result in one of three places: the consumer's own location when a single
consumer is a delivery shape (`direct`), an entry-zone stack slot when every read stays inside the
segment that produces the value (`stack`), and a frame slot when a read crosses a suspension
(`frame`). A
value container's slot takes the same placements, with the container's own writes and reads deciding
-- it has no direct placement, because the `br` that delivers into the container writes the slot
itself -- and so does a yield's resume value, which the driver writes into the task payload before
dispatching: a read that happens before the next suspension reads it in place and needs no slot
(`direct`), and only a read that crosses a further suspension needs the one the resume value save
fills (`frame`). The placements are an optimization, so losing one is not a compile error: values a
dropped placement carried move back into the frame, the byte count merely reports the growth, and
every other check stays green while the middle placement quietly stops existing. A loop-switch
operand has one placement: the entry-zone alloca that carries the switch's re-dispatch operand
across the back edge, never the frame. The event still carries the schema's frame fields; they are
derived as `total - stack`, so a change that drops the alloca shows up as a red gate rather than a
quietly larger frame. Which placements a program reached is only visible in a run, so this gate
reads the counts the lowering prints and fails when a placement reports no slot.

Four pins carry the delivery placements, one per delivery, and all run in a single engine invocation
because the keyword filter matches any of the names: `tests/zcall-result-placement.zig` claims all
three call-result placements, `tests/value-container-placement.zig` claims both container
placements, and `tests/resume-value-placement.zig` claims both resume-value placements together
with the loop shapes that make the decision dangerous (a value written and read inside one iteration
is safe, a read that crosses the iteration's second yield is not). A fifth pin,
`tests/loop-switch-stack-placement.zig`, suspends inside a loop-switch case and re-dispatches after
the resume, so the operand's stack count must stay nonzero. The counts are summed over the lowered
zfns of each case, and the per-zfn split is not asserted: a refactor may move a slot between zfns as
long as every placement is still reached somewhere in the case.

A second group pins exact counts for shapes where the placement is the observable: the dispatch
delivery (a call result or a resume value whose consumer is a `switch_dispatch` lands in the loop
switch's own slot (`direct`) when its callee write runs after the switch head store and before the
dispatch, and the same shape one suspension later keeps the frame placement, since the slot is an
entry-zone alloca reissued every drive), `tests/zcall-try-after-later-call.zig` (a call result read
by the lowered `try` after another suspension must take the frame placement), and the pinned
store-delivery shapes below: a store delivery is `direct` when the delivery can name the
destination after the call site's continuation label -- either the prologue already redirected the
store's operand at a slot pointer it emits above every continuation, or the admission compiled the
place into steps (`DeliveryPlace`: a constant address, a parameter's frame slot, a promoted
local's slot, a `runtime_nav_ptr`, and the projections, casts and comptime element views over
them) and the emitter replays them there -- and it stays on the caller-side slot when the place
bottoms out in a value such as a load, when the target pointer's AIR type cannot be reproduced by
the ABI's natural `*T` write (packed field, vector element, non-single pointer, alignment below the
result's ABI alignment), or when the reader does not run immediately after the call on its done
path. The value assertions in the pins are not the pin for these placements: a reissued stack
alloca may still hold the bytes an earlier drive wrote, so a misplaced value can read back
correctly. The count line is the observable, and each pin is a minimal shape whose counts change
only when the rule or the test does.

The store-delivery logic shapes cover every origin a destination can have and every step kind: an
`alloc` the prologue redirected (`.operand`), a constant address (`constant_or_abi_arg` root, bare
and through the interned `field` projection), a parameter's frame slot (`param` root, bare and with
a `bitcast` step), a promoted local's slot with a field projection (`local` root), and a
`runtime_nav_ptr` (`nav` root, bare and with a field projection). The shapes still on the
caller-side slot either bottom out in a load -- a value rather than a place the delivery can derive
again: a field of a parameter through the temporary Sema materialized for it, a comptime element of
a slice parameter, the same element at a runtime index, and a cell whose pointer local is rewritten
between the two stores -- or keep the store because the reader does not follow the call, the
destination pointer's lowering shape is not a natural `*T` (packed field, vector element, or
under-aligned pointer), or
the call result is defined outside the loop whose switch dispatches it. The `slice_elem_ptr` step's
comptime-index rule is outside this group: a write destination's slice value reaches that step
through the cell Sema materializes for it, and the load refusal comes first, so no case can pin the
rule. The step stays as the fail-closed answer for a frontend that stops materializing the slice.

The three thread deliveries are the placement-side guard for the thread contract (`z-spec.md`
§6.9): `tests/zcall-threadlocal-folded-const.zig` and
`tests/zcall-store-delivery-threadlocal-cross-thread.zig` put a `runtime_nav_ptr` destination across
a drive on another thread, and `tests/zcall-threadlocal-frozen-arg.zig` puts a thread-local address
through a `zcall` argument, where it is a value and must stay the evaluation point's. All three pin
`direct=1`. `tests/spawn-threadlocal-frozen-arg.zig` cannot join this group: its `@spawn` target has
no `zcall`, so it prints no count line, and the value assertion is the only observable it has.

`tests/zcall-operand-read-direct.zig` pins the register-value placement for a value read only as a
`zcall` operand: the read happens before the suspension, so the value must stay direct and the frame
count must stay zero. A spill here still runs correctly for this shape; only the count line shows it.
`tests/zfor-pointer-operand-cross-suspend.zig` pins the other side: the `zfor` condition's `zcall` is
a suspension the loop carries back around, so the pointer `getPtr()` returns must take the frame
slot; the case pins the placement sum and the one `register-value` crossing event.

Blind spots, by construction:
  * the gate proves a placement is reachable, not that it is chosen whenever it applies, so a rule
    that kept one slot on the stack placement while sending every other one to the frame would pass;
  * it is tied to those cases, so a change that makes any case reach its placements from different
    zfns is reported even when every delivery is intact;
  * the count lines themselves are trusted, so a placement whose counting is wrong in both
    directions reads as present;
  * the exact group pins one shape per placement, not the choice rule: a change that sent every
    other dispatch-fed value to the frame would still pass here, and only the corpus-level counts in
    `docs/perf-baseline.md` would show it.

Usage:
    python3 work/gates/check-placement-reach.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = (
    "zcall-result-placement",
    "value-container-placement",
    "resume-value-placement",
    "loop-switch-stack-placement",
    "switch-continue-call-result-operand",
    "switch-continue-call-result-operand-cross-suspend",
    "switch-continue-call-result-operand-outside-loop",
    "switch-continue-resume-value-operand",
    "switch-continue-resume-value-operand-cross-suspend",
    "zcall-try-after-later-call",
    "zcall-operand-read-direct",
    "zfor-pointer-operand-cross-suspend",
    "zcall-store-delivery-prologue-stable",
    "zcall-store-delivery-param-target",
    "zcall-store-delivery-param-target-loop",
    "zcall-store-delivery-derived-param-field",
    "zcall-store-delivery-derived-param-cast",
    "zcall-store-delivery-derived-index",
    "zcall-store-delivery-derived-index-runtime",
    "zcall-store-delivery-derived-field",
    "zcall-store-delivery-rewritten-cell",
    "zcall-store-delivery-global-target",
    "zcall-store-delivery-global-field",
    "zcall-store-delivery-threadlocal-target",
    "zcall-store-delivery-threadlocal-field",
    "zcall-threadlocal-folded-const",
    "zcall-store-delivery-threadlocal-cross-thread",
    "zcall-threadlocal-frozen-arg",
    "zcall-store-delivery-conditional-store",
    "zcall-store-delivery-ordered-store",
    "zcall-store-delivery-packed-field",
    "zcall-store-delivery-under-aligned-pointer",
    "zcall-store-delivery-vector-elem",
    "zcall-result-conditional-return",
)
RUN_ROOT = "work/log/gate-placement-reach"
CALL_RESULT_PLACEMENTS = ("direct", "stack", "frame")
CONTAINER_PLACEMENTS = ("stack", "frame")
RESUME_VALUE_PLACEMENTS = ("direct", "frame")
LOOP_SWITCH_PLACEMENTS = ("total", "stack", "frame", "stack_bytes", "frame_bytes")
CALL_RESULT_LINE = re.compile(
    r"call-result-placement: total=\d+ direct=(\d+) stack=(\d+) frame=(\d+)"
    r" direct_bytes=\d+ stack_bytes=\d+ frame_bytes=\d+"
)
CONTAINER_LINE = re.compile(r"value-container-placement: total=\d+ stack=(\d+) frame=(\d+)")
RESUME_VALUE_LINE = re.compile(r"resume-value-placement: total=\d+ direct=(\d+) frame=(\d+)")
REGISTER_VALUE_LINE = re.compile(r"register-value-placement: total=\d+ direct=(\d+) frame=(\d+)")
LOOP_SWITCH_LINE = re.compile(
    r"loop-switch-placement: total=(\d+) stack=(\d+) frame=(\d+)"
    r" stack_bytes=(\d+) frame_bytes=(\d+)"
)
# (case, count line, placement names in the line, expected counts). The two `cross-suspend` controls
# keep the frame placement with non-zero `frame`: a value whose reads cross a further suspension can
# only live in the frame. The try case pins the same rule for a read after a later suspension, whose
# value assertion alone cannot tell a frame slot from a stale reissued stack alloca.
EXACT_SHAPES = (
    ("switch-continue-call-result-operand", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("switch-continue-call-result-operand-cross-suspend", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "frame": 1}),
    # A call result defined outside the loop switch: the head store runs after a direct callee
    # write and would overwrite it before the dispatch re-enters the head.
    ("switch-continue-call-result-operand-outside-loop", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("switch-continue-resume-value-operand", RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS,
     {"direct": 1, "frame": 0}),
    ("switch-continue-resume-value-operand-cross-suspend", RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS,
     {"direct": 1, "frame": 1}),
    ("zcall-try-after-later-call", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 0, "frame": 1}),
    # The callee `idx` contributes one direct definition and the caller `operand_read` two; the
    # operand read is the one this pin is about, and it must not add a frame slot.
    ("zcall-operand-read-direct", REGISTER_VALUE_LINE, ("direct", "frame"),
     {"direct": 3, "frame": 0}),
    # The `zfor` condition's `zcall` is a suspension the loop carries back around, so the pointer
    # operand's register value must take a frame slot. The worker contributes direct=11 frame=1;
    # the leaf `next` contributes direct=11 frame=2 for its own values, so the case sums to
    # direct=22 frame=3. Losing the pointer's slot reads frame=2.
    ("zfor-pointer-operand-cross-suspend", REGISTER_VALUE_LINE, ("direct", "frame"),
     {"direct": 22, "frame": 3}),
    # A store delivery is `direct` when the delivery can name the destination after the continuation
    # label, and the count line is the only observable that separates the answers: every one of these
    # cases stores the same value through a same-typed pointer, so a rule that admitted them all -- or
    # refused them all -- still satisfies their value assertions. `compileStoreDestination` is the
    # discriminator: `prologue-stable` is the `.operand` origin (a frame `alloc` whose pointer the
    # entry zone derives), and every other `direct` case is `.rederived` with a place compiled into
    # steps -- `global-target` is a constant address (a `constant_or_abi_arg` root, no step), the
    # two `param-target` cases are a parameter's frame slot (a `param` root; once outside a loop, once
    # as a cycle
    # reader), `derived-param-cast` is that root plus a `bitcast` step, `derived-field` is a promoted
    # local's slot (`local` root) plus a field projection, and `threadlocal-target` is a
    # `runtime_nav_ptr` root whose address belongs to the thread running the drive. The four shapes
    # still on the caller-side slot all bottom out in a load -- a value, not a place the delivery can
    # derive again: a field of a parameter through its materialized temporary (`derived-param-field`),
    # a slice element at a comptime index (`derived-index`), the same at a runtime index
    # (`derived-index-runtime`), and a cell whose pointer local is rewritten between the two stores
    # (`rewritten-cell`).
    ("zcall-store-delivery-prologue-stable", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-param-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-param-target-loop", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # A field of a parameter through the temporary Sema materialized: the destination bottoms out in
    # a load of that cell, which is a value rather than a place the delivery can derive again, so
    # both zfns keep the caller-side slot.
    ("zcall-store-delivery-derived-param-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 2, "frame": 0}),
    # A cast over a parameter's frame slot: the place is the parameter leaf (a `param` root) with a
    # `bitcast` step on top, which is the shape that would reach the emitter's refusal arm as a
    # `.load` if the place were decoded after the prologue rewrote the leaf.
    ("zcall-store-delivery-derived-param-cast", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # An element of a slice parameter: the place bottoms out in a load of the slice temporary, so
    # the site keeps the caller-side slot.
    ("zcall-store-delivery-derived-index", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    # The same load-bottomed place at a runtime index: refused at the load, like the comptime one.
    ("zcall-store-delivery-derived-index-runtime", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    # The negative control: the destination's cell is named by a pointer local that is rewritten
    # between the two stores, so the place bottoms out in a load of a cell the delivery cannot
    # derive again and both sites keep the caller-side slot.
    ("zcall-store-delivery-rewritten-cell", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 2, "frame": 0}),
    ("zcall-store-delivery-derived-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-global-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # A field of a global: the frontend folds `&g.field` into one interned constant pointer whose
    # base is a `field` off the nav, so the place is still a `constant_or_abi_arg` root with no step
    # and the admission's `constAddressSurvivesResume` recurses through the `field` arm instead of
    # meeting a projection instruction.
    ("zcall-store-delivery-global-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-threadlocal-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # A field of a `threadlocal struct`: the composition of the two halves pinned above and below --
    # a `nav` root with a `field_ptr` step. The step must be replayed over the fresh nav, so the
    # projection lands in the delivering drive's instantiation.
    ("zcall-store-delivery-threadlocal-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # The thread contract's placement side (see the module doc): a `runtime_nav_ptr` destination and a
    # thread-local address routed through a `zcall` argument. Each prints exactly one line, and the
    # answer differs from the flag the destination's origin carries: the argument case is a value, so
    # it stays the evaluation point's, while the destination case is a place and belongs to the drive.
    ("zcall-threadlocal-folded-const", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-threadlocal-cross-thread", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-threadlocal-frozen-arg", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    # A direct target's reader must run immediately after the call on its done path: a store or
    # return in a conditional child body, or a store behind an intervening caller store, keeps the
    # caller-side slot. The conditional-return case has two sites: the conditional return falls back
    # (`stack=1`) while the outer unconditional store delivery stays direct (`direct=1`).
    ("zcall-store-delivery-conditional-store", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-ordered-store", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-result-conditional-return", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 1, "frame": 0}),
    # A packed-field destination, a vector element destination, and a pointer aligned below the
    # result type's ABI alignment cannot use the natural `*T` write the hidden result pointer
    # performs, so all keep the caller-side slot and the ordinary store lowering (packed
    # read-modify-write, element insertion, source alignment).
    ("zcall-store-delivery-packed-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-under-aligned-pointer", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-vector-elem", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
)


def count_totals(pins, case: str, pattern: re.Pattern, fields: int) -> list[int]:
    """Sum one case's count line, failing when the line the gate depends on was not printed."""
    totals, seen = sum_event_fields(pins.text(case), pattern, fields)
    if not seen:
        sys.exit(f"no counts in the pins for {case}: is the lowering still printing it?")
    return totals


def main() -> int:
    pins = run_pins(CASES, RUN_ROOT)
    pins.require_pass()
    gaps: list[str] = []
    faults: list[str] = []
    for case, pattern, names in (
        (CASES[0], CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS),
        (CASES[1], CONTAINER_LINE, CONTAINER_PLACEMENTS),
        (CASES[2], RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS),
    ):
        totals = count_totals(pins, case, pattern, len(names))
        summary = " ".join(f"{name}={count}" for name, count in zip(names, totals))
        print(f"{case}: {summary} total={sum(totals)}")
        gaps += [f"{case}:{name}" for name, count in zip(names, totals) if count == 0]
    # The loop-switch event keeps the whole placement schema, so it is read as one line rather than
    # as a subset: `stack` must carry the operand, the frame fields must stay zero, and `total` must
    # be their sum.
    loop_totals = count_totals(pins, CASES[3], LOOP_SWITCH_LINE, len(LOOP_SWITCH_PLACEMENTS))
    total, stack, frame, stack_bytes, frame_bytes = loop_totals
    print(
        f"{CASES[3]}: total={total} stack={stack} frame={frame} "
        f"stack_bytes={stack_bytes} frame_bytes={frame_bytes}"
    )
    if stack == 0:
        gaps.append(f"{CASES[3]}:stack")
    if total != stack + frame:
        faults.append(f"{CASES[3]}: total {total} != stack {stack} + frame {frame}")
    if frame != 0 or frame_bytes != 0:
        faults.append(f"{CASES[3]}: loop-switch operand reached the frame")
    if stack > 0 and stack_bytes == 0:
        faults.append(f"{CASES[3]}: {stack} stack slot(s) but no stack bytes")
    # The exact group, one pin per shape: the counts are the pin (see the module doc).
    for case, pattern, names, want in EXACT_SHAPES:
        totals = count_totals(pins, case, pattern, len(names))
        got = dict(zip(names, totals))
        print(f"{case}: " + " ".join(f"{name}={got[name]}" for name in names))
        for name, expected in want.items():
            if got[name] != expected:
                faults.append(f"{case}: {name}={got[name]}, want {expected}")
    pointer_events = pins.text("zfor-pointer-operand-cross-suspend").count(
        "live-across-suspend: kind=register_value"
    )
    print(f"zfor-pointer-operand-cross-suspend: register_value_events={pointer_events}")
    if pointer_events != 1:
        faults.append(
            "zfor-pointer-operand-cross-suspend: expected one register-value crossing event, "
            f"got {pointer_events}"
        )
    if gaps:
        sys.exit(f"placement gap: no slot reached {', '.join(gaps)}")
    if faults:
        sys.exit("placement shape broken: " + "; ".join(faults))
    return 0

if __name__ == "__main__":
    sys.exit(main())
