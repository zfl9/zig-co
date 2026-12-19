#!/usr/bin/env python3
"""Pin the on-demand `.alloc` storage placement reached by the derived-address and drive-argument
shapes.

The gate name describes the observable property, not a module: there is no `AllocStorage`
module (its pointer-flow role lives in `PointerFlow` and `SlotLayout`).

The `alloc` promotion rule is an optimization: an `.alloc` left in the frame still runs, so the value
assertions in the corpus cannot distinguish a working closure from one that stopped recognizing a
safe derivation. These pins make the placement counts the observable. The same-segment case must keep
every local on the stack, the cross-segment and ordinary-call cases must move theirs into the frame,
and the two spawn pins must distinguish a drive argument in the spawn's own segment from one whose
pointer value crossed a suspension first.

The reason lines separate the shapes the counts cannot: `alloc-derived-address-loop-carried` is
reached by a suspension the loop carries back around the read, which the lowering names in a
`live-across-suspend: func=... kind=alloc` line, while `alloc-derived-address-cross-segment` is reached by a
suspension written between the two and reports no such line. Both end in the same primary promotion
reason (`reason=crosses_suspend`), while `also_reason=` records the secondary reasons separately,
so the event is what tells a loop-carried crossing from an ordinary one.

The counts are summed per case, not per zfn: a case may contain several independent shapes, and the
pin is that each side of the rule is reached somewhere in the case.

`alloc-br-block-result` covers the one value the escape table used to close: a pointer delivered through
a block's result. The branch hands the value to the block and the block's result is what the later
consumer names, so the address stays inside the closure -- the placement question is only whether a
suspension stands between the storage and a read, which is why the case has one zfn of each kind plus
the shape whose read the loop carries back around a suspension.

`alloc-init-*` pins the logical establishment anchor of a local whose earliest non-silent use is
its initializing store. A `var x = zcall f(); return x;` or `var x = @yield(); return x;` keeps the
storage on the stack and the yield case keeps its resume value direct (resume values have no stack
gear); a merged if-expression with one static store is supported; a second zcall between the store
and the read, a branch with one store per path, and an address escape all stay in the frame. The
positive cases also assert no `debug-drop` record, which pins the debug-record home to the same
anchor, and the branch pin reaches `crosses_suspend` for the fail-closed multiple-path shape.

`alloc-observe-cross-suspend` covers the read roles that are neither accesses nor escapes. An
observation reads the address value (a compare, a `@prefetch`, and the same compare under
`@setFloatMode(.optimized)`, which is a separate AIR tag); a carrier-field read reads a sibling
field of the aggregate that carries the address (a slice's length, a union's tag). Neither touches
the storage the address names, so neither is an access -- but both read a value the declaring
segment produced, so a read that reaches a later segment needs a frame home exactly like an access
does. The last zfn in the case runs the same reads before the yield, which keeps both of its locals
(the array and the slice materialization) on the stack; without that side, a rule that framed every
such read would still read green here.

`alloc-derived-address-cross-segment` also holds the two cell shapes: an address stored into a source
`var p: *T` before the yield and read through it after. Those follow the cell state machine (`store`
into an alloc cell, `load` back out of it) rather than a bare derived pointer, which is why the case
counts both the cell and its pointee.

`alloc-atomic-*` and `alloc-switch-intptr-*` cover the roles that split on the operand rather than
on the tag: an atomic pointer operand is a synchronous access (stack in the declaring segment,
frame when it crosses), an address in an atomic value position is a publication (the local is
framed even when every use is in the declaring segment, and the run must print `alloc-escape`
naming the tag), and a switch key derived from the address is an observation (stack when the key is
read in the declaring segment, frame when its read crosses a suspension). Each side is a pin: a
tag-level escape reads the same-segment cases as frame, and a tag-level access reads the
cross-segment cases as stack.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

CASES = (
    "alloc-loop-exit-not-carried",
    "alloc-br-block-result",
    "alloc-observe-cross-suspend",
    "alloc-derived-address-same-segment",
    "alloc-derived-address-cross-segment",
    "alloc-derived-address-loop-carried",
    "alloc-drive-arg-same-segment",
    "alloc-drive-arg-cross-segment",
    "alloc-call-return-address",
    "alloc-init-zcall-stack",
    "alloc-init-yield-stack",
    "alloc-init-zcall-cross-segment",
    "alloc-init-zcall-address-escape",
    "alloc-init-zcall-branch-init",
    "alloc-init-zcall-cleanup",
    "alloc-atomic-same-segment",
    "alloc-atomic-cross-segment",
    "alloc-atomic-value-escape",
    "alloc-switch-intptr-same-segment",
    "alloc-switch-intptr-cross-segment",
)
RUN_ROOT = "work/log/gate-alloc-placement-reach"
ALLOC_LINE = re.compile(r"alloc-placement: func=\d+ total=(\d+) stack=(\d+) frame=(\d+)")
PROMOTION_LINE = re.compile(r"alloc-promotion: func=\d+ inst=\d+ reason=(crosses_suspend|address_escape)\b")
LIVE_ACROSS_ALLOC = re.compile(r"live-across-suspend: func=\d+ kind=alloc\b")
RESUME_DIRECT = re.compile(r"resume-value-placement: func=\d+ total=1 direct=1 frame=0\b")


def promotion_count(text: str, reason: str) -> int:
    return sum(1 for match in PROMOTION_LINE.finditer(text) if match.group(1) == reason)

# A case's expected aggregate placement. `same` and `drive-same` keep every local on the stack;
# `cross`, `drive-cross` and the ordinary call move them into the frame. `loop` has two locals
# (the array and local materialization), both separated by a suspension the loop carries
# back around the read.
EXACT = {
    # Two zfns, both counted: the loop that exits after its suspension carries nothing around, so only
    # its loop counter -- read at the head, written by the continue expression after the yield -- is
    # promoted, and its two array-driven locals stay on the stack. The control loop comes back around,
    # so all three of its locals are promoted. A rule that framed the first shape too reads 5 here,
    # and one that kept the second on the stack reads 1.
    "alloc-loop-exit-not-carried": {"total": 6, "stack": 2, "frame": 4},
    "alloc-derived-address-same-segment": {"total": 5, "stack": 5, "frame": 0},
    "alloc-derived-address-cross-segment": {"total": 10, "stack": 0, "frame": 10},
    "alloc-derived-address-loop-carried": {"total": 2, "stack": 0, "frame": 2},
    # The explicit `task.free(alloc)` in the spawning zfn materializes the task handle as a second
    # `.alloc`, so each pin has one more total/stack slot than the storage shape alone. The frame
    # count is unchanged: the same-segment pointee stays on the stack, and the cross-segment one
    # still moves to the frame.
    "alloc-drive-arg-same-segment": {"total": 2, "stack": 2, "frame": 0},
    "alloc-drive-arg-cross-segment": {"total": 2, "stack": 1, "frame": 1},
    "alloc-call-return-address": {"total": 1, "stack": 0, "frame": 1},
    # The initializing store establishes the local's live range when no earlier non-silent use
    # exists and the store dominates the rest. Both init shapes keep the storage on the stack.
    "alloc-init-zcall-stack": {"total": 1, "stack": 1, "frame": 0},
    "alloc-init-yield-stack": {"total": 1, "stack": 1, "frame": 0},
    # A later zcall between the initializing store and the read still crosses.
    "alloc-init-zcall-cross-segment": {"total": 1, "stack": 0, "frame": 1},
    # Returning the address and passing it to an ordinary call both escape.
    "alloc-init-zcall-address-escape": {"total": 2, "stack": 0, "frame": 2},
    # Two branch-local stores do not dominate each other (fail-closed crossing); the merged
    # if-expression has one store after both suspended arms, which does dominate.
    "alloc-init-zcall-branch-init": {"total": 2, "stack": 1, "frame": 1},
    # The cancel cleanup body takes the address, so the initializing store cannot anchor it.
    "alloc-init-zcall-cleanup": {"total": 1, "stack": 0, "frame": 1},
    # Four locals: the block-result address read after the yield, the one whose reads all precede the
    # yield, and the two the loop-carried shape promotes (its accumulator is read after the yield and
    # its counter is written on the far side of it). Treating a block result as an escape reads 0/4
    # here, and losing the back-edge clause reads 2/4.
    "alloc-br-block-result": {"total": 4, "stack": 1, "frame": 3},
    # Six non-access zfns plus the same-segment control, eight locals. The strict compare, the
    # optimized-mode compare, the prefetch, the slice length and the union tag run after the yield,
    # so five locals are promoted by `crosses_suspend`; the control zfn runs the same reads before
    # the yield, so both of its locals stay on the stack.
    #
    # The eighth local is the union zfn's pointee: the address is stored into the union payload, a
    # holder the closure does not follow, so it is framed by `address_escape` while the union value
    # beside it crosses the suspension. Both reasons are counted separately below, which is what
    # makes a role lost to `else => escape` visible: it moves a local from one reason to the other
    # without changing the totals.
    #
    # Both directions are observable. A rule that never asks the segment question for observations
    # or carrier fields reads the five as stack-resident (8/0); a rule that frames every such read
    # reads the control zfn's as frame slots (0/8).
    "alloc-observe-cross-suspend": {"total": 8, "stack": 2, "frame": 6},
    # The atomic pointer operand is a synchronous access. Three locals in two zfns (the u32 cell and
    # the cell-load zfn's target and slot), every use in the declaring segment: all three stay on
    # the stack. A tag-level escape reads 3/0/3 here.
    "alloc-atomic-same-segment": {"total": 3, "stack": 3, "frame": 0},
    # The same access after a suspension: the pointer operand still asks the segment question, so
    # the local crosses (frame). It must not be reported as an escape.
    "alloc-atomic-cross-segment": {"total": 1, "stack": 0, "frame": 1},
    # The address value is published by the atomic store, so the local it names is framed while the
    # slot it is stored into stays on the stack (the plain init store derived into that cell).
    "alloc-atomic-value-escape": {"total": 2, "stack": 1, "frame": 1},
    # A switch key derived from the address is an observation: the bits are read, no storage behind
    # them is touched, so the local stays on the stack.
    "alloc-switch-intptr-same-segment": {"total": 1, "stack": 1, "frame": 0},
    # The key is read after a suspension, so the observation crosses and the local is framed.
    "alloc-switch-intptr-cross-segment": {"total": 1, "stack": 0, "frame": 1},
}


def main() -> int:
    pins = run_pins(CASES, RUN_ROOT)
    pins.require_pass()
    faults: list[str] = []
    for case, want in EXACT.items():
        totals, seen = sum_event_fields(pins.text(case), ALLOC_LINE, 3)
        if not seen:
            sys.exit(f"no alloc-placement counts for {case}: is the lowering still printing them?")
        got = dict(zip(("total", "stack", "frame"), totals))
        print(f"{case}: " + " ".join(f"{name}={got[name]}" for name in got))
        for name, expected in want.items():
            if got[name] != expected:
                faults.append(f"{case}: {name}={got[name]}, want {expected}")
    # The reason and event lines are what make the loop and escape pins distinguishable from a
    # crossing that happens to produce the same counts.
    loop_text = pins.text("alloc-derived-address-loop-carried")
    if promotion_count(loop_text, "crosses_suspend") == 0:
        faults.append("alloc-derived-address-loop-carried: crosses_suspend reason not reached")
    if LIVE_ACROSS_ALLOC.search(loop_text) is None:
        faults.append("alloc-derived-address-loop-carried: no crossing the loop carries back")
    cross_text = pins.text("alloc-derived-address-cross-segment")
    if promotion_count(cross_text, "crosses_suspend") == 0:
        faults.append("alloc-derived-address-cross-segment: crosses_suspend reason not reached")
    if LIVE_ACROSS_ALLOC.search(cross_text) is not None:
        faults.append("alloc-derived-address-cross-segment: crossing reported as loop-carried")
    if promotion_count(pins.text("alloc-call-return-address"), "address_escape") == 0:
        faults.append("alloc-call-return-address: address_escape reason not reached")
    atomic_same = pins.text("alloc-atomic-same-segment")
    if "alloc-promotion:" in atomic_same:
        faults.append("alloc-atomic-same-segment: a same-segment atomic access still promotes the local")
    atomic_cross = pins.text("alloc-atomic-cross-segment")
    if promotion_count(atomic_cross, "crosses_suspend") == 0:
        faults.append("alloc-atomic-cross-segment: crosses_suspend reason not reached")
    if "address_escape" in atomic_cross:
        faults.append("alloc-atomic-cross-segment: the atomic pointer operand is read as an escape")
    atomic_value = pins.text("alloc-atomic-value-escape")
    if promotion_count(atomic_value, "address_escape") == 0:
        faults.append("alloc-atomic-value-escape: the atomic value position did not escape")
    # The event is the promotion's tag attribution; it is what makes "which use framed this local"
    # answerable from the transcript, so it is asserted rather than left to the log-schema text.
    if (
        re.search(r"alloc-escape: func=\d+ inst=\d+ ", atomic_value) is None
        or "tag=atomic_store_seq_cst state=address" not in atomic_value
    ):
        faults.append("alloc-atomic-value-escape: no alloc-escape attribution for the value position")
    switch_same = pins.text("alloc-switch-intptr-same-segment")
    if "alloc-promotion:" in switch_same:
        faults.append("alloc-switch-intptr-same-segment: the switch key is still read as an escape")
    switch_cross = pins.text("alloc-switch-intptr-cross-segment")
    if promotion_count(switch_cross, "crosses_suspend") == 0:
        faults.append("alloc-switch-intptr-cross-segment: crosses_suspend reason not reached")
    if "address_escape" in switch_cross:
        faults.append("alloc-switch-intptr-cross-segment: the switch key is read as an escape")
    if promotion_count(pins.text("alloc-drive-arg-cross-segment"), "crosses_suspend") == 0:
        faults.append("alloc-drive-arg-cross-segment: crosses_suspend reason not reached")
    br_text = pins.text("alloc-br-block-result")
    if promotion_count(br_text, "crosses_suspend") == 0:
        faults.append("alloc-br-block-result: crosses_suspend reason not reached")
    if LIVE_ACROSS_ALLOC.search(br_text) is None:
        faults.append("alloc-br-block-result: no crossing the loop carries back")
    if "address_escape" in br_text:
        faults.append("alloc-br-block-result: a block result is still read as an escape")
    obs_text = pins.text("alloc-observe-cross-suspend")
    if promotion_count(obs_text, "crosses_suspend") != 5:
        faults.append("alloc-observe-cross-suspend: a crossing read is not reported as crosses_suspend")
    if promotion_count(obs_text, "address_escape") != 1:
        faults.append("alloc-observe-cross-suspend: the union payload escape is not reported as address_escape")
    init_zcall = pins.text("alloc-init-zcall-stack")
    if "alloc-promotion:" in init_zcall:
        faults.append("alloc-init-zcall-stack: an initializing-store-anchored local was promoted")
    if "debug-drop:" in init_zcall:
        faults.append("alloc-init-zcall-stack: the initializing-store anchor lost the local's debug home")
    init_yield = pins.text("alloc-init-yield-stack")
    if "alloc-promotion:" in init_yield:
        faults.append("alloc-init-yield-stack: an initializing-store-anchored local was promoted")
    if "debug-drop:" in init_yield:
        faults.append("alloc-init-yield-stack: the initializing-store anchor lost the local's debug home")
    if RESUME_DIRECT.search(init_yield) is None:
        faults.append("alloc-init-yield-stack: the resume value did not stay direct")
    init_cross = pins.text("alloc-init-zcall-cross-segment")
    if promotion_count(init_cross, "crosses_suspend") != 1:
        faults.append("alloc-init-zcall-cross-segment: the later zcall crossing is not reported")
    if "address_escape" in init_cross or LIVE_ACROSS_ALLOC.search(init_cross) is not None:
        faults.append("alloc-init-zcall-cross-segment: the crossing reason or event is misattributed")
    init_escape = pins.text("alloc-init-zcall-address-escape")
    if promotion_count(init_escape, "address_escape") != 2:
        faults.append("alloc-init-zcall-address-escape: both escape sites are not reported")
    if promotion_count(init_escape, "crosses_suspend") != 0:
        faults.append("alloc-init-zcall-address-escape: an escape site was reported as a crossing")
    init_branch = pins.text("alloc-init-zcall-branch-init")
    if promotion_count(init_branch, "crosses_suspend") != 1:
        faults.append("alloc-init-zcall-branch-init: the multiple-path store was not framed as a crossing")
    if "address_escape" in init_branch:
        faults.append("alloc-init-zcall-branch-init: the multiple-path store was reported as an escape")
    init_cleanup = pins.text("alloc-init-zcall-cleanup")
    if promotion_count(init_cleanup, "crosses_suspend") != 1:
        faults.append("alloc-init-zcall-cleanup: the cancel-cleanup use did not cross")
    if "address_escape" in init_cleanup:
        faults.append("alloc-init-zcall-cleanup: the cleanup address use was reported as an escape")
    if faults:
        sys.exit("alloc storage placement broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
