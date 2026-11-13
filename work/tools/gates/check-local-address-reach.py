#!/usr/bin/env python3
"""Pin the on-demand local placement reached by the derived-address and drive-argument shapes.

The local promotion rule is an optimization: a local left in the frame still runs, so the value
assertions in the corpus cannot distinguish a working closure from one that stopped recognizing a
safe derivation. These pins make the placement counts the observable. The same-segment case must keep
every local on the stack, the cross-segment and ordinary-call cases must move theirs into the frame,
and the two spawn pins must distinguish a drive argument in the spawn's own segment from one whose
pointer value crossed a suspension first.

The reason lines separate the shapes the counts cannot: `local-derived-address-loop-carried` is
reached by a suspension the loop carries back around the read, which the lowering names in a
`live-across-suspend: kind=local` line, while `local-derived-address-cross-segment` is reached by a
suspension written between the two and reports no such line. Both end in the same promotion reason
(`crosses_suspend`), so the event is what tells a loop-carried crossing from an ordinary one.

The counts are summed per case, not per zfn: a case may contain several independent shapes, and the
pin is that each side of the rule is reached somewhere in the case.

`local-br-block-result` covers the one value the escape table used to close: a pointer delivered through
a block's result. The branch hands the value to the block and the block's result is what the later
consumer names, so the address stays inside the closure -- the placement question is only whether a
suspension stands between the storage and a read, which is why the case has one zfn of each kind plus
the shape whose read the loop carries back around a suspension.

`local-observe-cross-suspend` covers the read roles that are neither accesses nor escapes. An
observation reads the address value (a compare, a `@prefetch`, and the same compare under
`@setFloatMode(.optimized)`, which is a separate AIR tag); a carrier-field read reads a sibling
field of the aggregate that carries the address (a slice's length, a union's tag). Neither touches
the storage the address names, so neither is an access -- but both read a value the declaring
segment produced, so a read that reaches a later segment needs a frame home exactly like an access
does. The last zfn in the case runs the same reads before the yield, which keeps both of its locals
(the array and the slice materialization) on the stack; without that side, a rule that framed every
such read would still read green here.

`local-derived-address-cross-segment` also holds the two cell shapes: an address stored into a source
`var p: *T` before the yield and read through it after. Those follow the cell state machine (`store`
into an alloc cell, `load` back out of it) rather than a bare derived pointer, which is why the case
counts both the cell and its pointee.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

CASES = (
    "local-loop-exit-not-carried",
    "local-br-block-result",
    "local-observe-cross-suspend",
    "local-derived-address-same-segment",
    "local-derived-address-cross-segment",
    "local-derived-address-loop-carried",
    "local-drive-arg-same-segment",
    "local-drive-arg-cross-segment",
    "local-call-return-address",
)
RUN_ROOT = "work/log/gate-local-address-reach"
ALLOC_LINE = re.compile(r"alloc-placement: total=(\d+) stack=(\d+) frame=(\d+)")

# A case's expected aggregate placement. `same` and `drive-same` keep every local on the stack;
# `cross`, `drive-cross` and the ordinary call move them into the frame. `loop` has two locals
# (the array and the loop-switch materialization), both separated by a suspension the loop carries
# back around the read.
EXACT = {
    # Two zfns, both counted: the loop that exits after its suspension carries nothing around, so only
    # its loop counter -- read at the head, written by the continue expression after the yield -- is
    # promoted, and its two array-driven locals stay on the stack. The control loop comes back around,
    # so all three of its locals are promoted. A rule that framed the first shape too reads 5 here,
    # and one that kept the second on the stack reads 1.
    "local-loop-exit-not-carried": {"total": 6, "stack": 2, "frame": 4},
    "local-derived-address-same-segment": {"total": 5, "stack": 5, "frame": 0},
    "local-derived-address-cross-segment": {"total": 10, "stack": 0, "frame": 10},
    "local-derived-address-loop-carried": {"total": 2, "stack": 0, "frame": 2},
    "local-drive-arg-same-segment": {"total": 1, "stack": 1, "frame": 0},
    "local-drive-arg-cross-segment": {"total": 1, "stack": 0, "frame": 1},
    "local-call-return-address": {"total": 1, "stack": 0, "frame": 1},
    # Four locals: the block-result address read after the yield, the one whose reads all precede the
    # yield, and the two the loop-carried shape promotes (its accumulator is read after the yield and
    # its counter is written on the far side of it). Treating a block result as an escape reads 0/4
    # here, and losing the back-edge clause reads 2/4.
    "local-br-block-result": {"total": 4, "stack": 1, "frame": 3},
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
    "local-observe-cross-suspend": {"total": 8, "stack": 2, "frame": 6},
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
    loop_text = pins.text("local-derived-address-loop-carried")
    if "local-promotion: reason=crosses_suspend" not in loop_text:
        faults.append("local-derived-address-loop-carried: crosses_suspend reason not reached")
    if "live-across-suspend: kind=local" not in loop_text:
        faults.append("local-derived-address-loop-carried: no crossing the loop carries back")
    cross_text = pins.text("local-derived-address-cross-segment")
    if "local-promotion: reason=crosses_suspend" not in cross_text:
        faults.append("local-derived-address-cross-segment: crosses_suspend reason not reached")
    if "live-across-suspend: kind=local" in cross_text:
        faults.append("local-derived-address-cross-segment: crossing reported as loop-carried")
    if "local-promotion: reason=address_escape" not in pins.text("local-call-return-address"):
        faults.append("local-call-return-address: address_escape reason not reached")
    if "local-promotion: reason=crosses_suspend" not in pins.text("local-drive-arg-cross-segment"):
        faults.append("local-drive-arg-cross-segment: crosses_suspend reason not reached")
    br_text = pins.text("local-br-block-result")
    if "local-promotion: reason=crosses_suspend" not in br_text:
        faults.append("local-br-block-result: crosses_suspend reason not reached")
    if "live-across-suspend: kind=local" not in br_text:
        faults.append("local-br-block-result: no crossing the loop carries back")
    if "address_escape" in br_text:
        faults.append("local-br-block-result: a block result is still read as an escape")
    obs_text = pins.text("local-observe-cross-suspend")
    if obs_text.count("local-promotion: reason=crosses_suspend") != 5:
        faults.append("local-observe-cross-suspend: a crossing read is not reported as crosses_suspend")
    if obs_text.count("local-promotion: reason=address_escape") != 1:
        faults.append("local-observe-cross-suspend: the union payload escape is not reported as address_escape")
    if faults:
        sys.exit("local address placement broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
