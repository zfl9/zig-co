#!/usr/bin/env python3
"""Pin alloc placement counts, reason lines and escape attribution.

Checks the pre-optimization IR and placement events of the pin cases: exact stack/frame counts per
case, loop-carried versus ordinary crossings through `live-across-suspend` and `alloc-promotion`
reason lines, and `alloc-escape` attribution by AIR tag. Value assertions cannot observe placement;
the counts are the evidence.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

CASES = (
    "alloc-loop-exit-not-carried",
    "alloc-branch-block-result",
    "alloc-observe-cross-suspend",
    "alloc-derived-address-same-segment",
    "alloc-derived-address-cross-segment",
    "alloc-derived-address-loop-carried",
    "alloc-drive-argument-same-segment",
    "alloc-drive-argument-cross-segment",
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
    "alloc-switch-int-from-ptr-same-segment",
    "alloc-switch-int-from-ptr-cross-segment",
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
    "alloc-drive-argument-same-segment": {"total": 2, "stack": 2, "frame": 0},
    "alloc-drive-argument-cross-segment": {"total": 2, "stack": 1, "frame": 1},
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
    "alloc-branch-block-result": {"total": 4, "stack": 1, "frame": 3},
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
    "alloc-switch-int-from-ptr-same-segment": {"total": 1, "stack": 1, "frame": 0},
    # The key is read after a suspension, so the observation crosses and the local is framed.
    "alloc-switch-int-from-ptr-cross-segment": {"total": 1, "stack": 0, "frame": 1},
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
    switch_same = pins.text("alloc-switch-int-from-ptr-same-segment")
    if "alloc-promotion:" in switch_same:
        faults.append("alloc-switch-int-from-ptr-same-segment: the switch key is still read as an escape")
    switch_cross = pins.text("alloc-switch-int-from-ptr-cross-segment")
    if promotion_count(switch_cross, "crosses_suspend") == 0:
        faults.append("alloc-switch-int-from-ptr-cross-segment: crosses_suspend reason not reached")
    if "address_escape" in switch_cross:
        faults.append("alloc-switch-int-from-ptr-cross-segment: the switch key is read as an escape")
    if promotion_count(pins.text("alloc-drive-argument-cross-segment"), "crosses_suspend") == 0:
        faults.append("alloc-drive-argument-cross-segment: crosses_suspend reason not reached")
    br_text = pins.text("alloc-branch-block-result")
    if promotion_count(br_text, "crosses_suspend") == 0:
        faults.append("alloc-branch-block-result: crosses_suspend reason not reached")
    if LIVE_ACROSS_ALLOC.search(br_text) is None:
        faults.append("alloc-branch-block-result: no crossing the loop carries back")
    if "address_escape" in br_text:
        faults.append("alloc-branch-block-result: a block result is still read as an escape")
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
