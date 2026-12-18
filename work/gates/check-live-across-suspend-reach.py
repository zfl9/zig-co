#!/usr/bin/env python3
"""Check that the crossings no linear reading can see stay reachable, for register-value slots, z
instruction slots, block-parameter slots and allocs.

Every placement rule asks the emitted control-flow graph whether a suspend point stands between a
definition and a read. Most crossings sit between the two in emission order, and a linear reading of
the emission order finds those. One shape it cannot: the read is written down *before* the suspension,
and the loop is what carries it around to execute again on the far side. That shape is what costs the
frame, and each site names it in a `live-across-suspend: func=... kind=...` line when it decides on one: a
register value that needs a slot, a z instruction result that cannot stay in its segment, a
container slot that has to leave the stack, and an alloc that is promoted (the promotion reason
`crosses_suspend` names the criterion itself).

All four are silent when they stop firing. Losing one is not a compile error, the frame merely
grows, and the corpus stays green -- which is exactly how the hole these rules close survived a full
waterline before it was found. Only a run shows whether a rule was reached, so this gate runs the
pins with the pass log on and fails when any kind or the promotion reason reports nothing.

The pins are four cases chosen for the kinds they reach, and the counts are summed across them: a
refactor may move a hit from one case to another as long as every kind is still reached somewhere.
`tests/z-inst-slot-loop-carried.zig` reaches the z instruction slot (the one kind with a single pin,
since the z instruction slot only exists for a value a loop carries),
`tests/while-let-loop-suspend.zig` and `tests/control-loop-continue-label.zig` and
`tests/zfn-block-param-loop-carried.zig` reach the block-parameter slot, and
`tests/loop-switch-stack-placement.zig` reaches the register-value slot: a value read on the
re-dispatch path after a case body suspended.

`live-across-suspend` is the count event; `crosses_suspend` is the promotion reason that names the
criterion whichever shape reached it. The two share no spelling, so `grep live-across-suspend` and
`grep crosses_suspend` answer different questions.

Blind spots, by construction:
  * reachability is not correctness: a rule that fires on every value would pass, and so would one
    that fires with the wrong answer, so this gate complements the pins that check behaviour, it
    does not replace them;
  * the count lines are trusted, so a rule whose counting is wrong in both directions reads as
    present;
  * the sum hides which case a kind was reached from, so a rule that fires only for one case's
    shape still passes as long as that case is a pin.

Usage:
    python3 work/gates/check-live-across-suspend-reach.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, count_event_subjects, run_pins  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = (
    "z-inst-slot-loop-carried",
    "while-let-loop-suspend",
    "control-loop-continue-label",
    "loop-switch-stack-placement",
    "zfn-block-param-loop-carried",
)
RUN_ROOT = "work/log/gate-live-across-suspend-reach"
COUNT_KINDS = ("z_value", "block_param", "register_value", "alloc")
CROSSES_REASON = "crosses_suspend"
SUSPEND_LINE = re.compile(r"live-across-suspend: func=\d+ kind=(\w+) ")
PROMOTION_LINE = re.compile(r"alloc-promotion: func=\d+ inst=\d+ reason=(\w+)")


def count_totals(pins: Pins) -> tuple[dict[str, int], dict[str, int], bool]:
    """Sum the counts over the pins, and report whether the promotion line was printed at all."""
    totals = dict.fromkeys(COUNT_KINDS, 0)
    promoted: dict[str, int] = {}
    saw_promotion = False
    for case in CASES:
        text = pins.text(case)
        per_case: dict[str, int] = dict.fromkeys(COUNT_KINDS, 0)
        counts, _ = count_event_subjects(text, SUSPEND_LINE)
        for kind, hits in counts.items():
            totals[kind] = totals.get(kind, 0) + hits
            if kind in per_case:
                per_case[kind] = hits
        reasons, seen_here = count_event_subjects(text, PROMOTION_LINE)
        saw_promotion = saw_promotion or seen_here
        for reason, hits in reasons.items():
            promoted[reason] = promoted.get(reason, 0) + hits
        summary = " ".join(f"{kind}={per_case[kind]}" for kind in COUNT_KINDS)
        print(f"{case}: {summary}")
    return totals, promoted, saw_promotion


def main() -> int:
    pins = run_pins(CASES, RUN_ROOT)
    totals, promoted, saw_promotion = count_totals(pins)
    print("live-across-suspend: " + " ".join(f"{kind}={totals[kind]}" for kind in COUNT_KINDS))
    print("promotion: " + " ".join(f"{reason}={count}" for reason, count in sorted(promoted.items())))
    # A pin that fails is a failure on its own, and so is a count line that stopped being printed.
    # Both are reported together with the kind counts, because a dead rule makes its own pin fail:
    # the failure alone would send a reader to the wrong place.
    problems: list[str] = []
    if pins.rc != 0:
        problems.append(f"the pins did not all pass (rc={pins.rc}):\n{pins.output[-2000:]}")
    if not saw_promotion:
        problems.append("no promotion counts in the pins: is the lowering still printing it?")
    gaps = [kind for kind in COUNT_KINDS if totals[kind] == 0]
    if promoted.get(CROSSES_REASON, 0) == 0:
        gaps.append(f"promotion:{CROSSES_REASON}")
    if gaps:
        problems.append(f"crossing criterion unreachable: no hit for {', '.join(gaps)}")
    if problems:
        sys.exit("\n".join(problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
