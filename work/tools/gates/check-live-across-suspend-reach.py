#!/usr/bin/env python3
"""Check that the loop-carried criteria stay reachable, for spill sets, z instruction slots and allocs.

The lowering decides whether a value survives a suspension by comparing linear positions, and a
loop's second iteration re-enters the same body it left, so a linear comparison alone cannot see a
read that the back edge carries. Three rules exist to close that hole, and each names its decision in
`live-across-suspend: kind=...` when it fires, because every one of them is about a value that has to
stay reachable across a suspend point: a spill set keeps the value when a use is loop-carried, a z
instruction slot keeps it for the same reason, and an alloc stays on the stack only when no use is
loop-carried (the promotion reason names the rule that decided).

All three are silent when they stop firing. Losing one is not a compile error, the frame merely
grows, and the corpus stays green -- which is exactly how the hole this rule closes survived a
full waterline before it was found. Only a run shows whether a rule was reached, so this gate runs
the pins with the pass log on and fails when any kind or the loop-carried promotion reason reports
nothing.

The pins are three cases chosen for the kinds they reach, and the counts are summed across them: a
refactor may move a hit from one case to another as long as every kind is still reached somewhere.
`tests/z-inst-slot-loop-carried.zig` reaches the z instruction slot (the one kind with a single
pin, since the z instruction slot only exists for a value a loop carries),
`tests/while-let-loop-suspend.zig` reaches the container slot, and
`tests/control-loop-continue-label.zig` reaches the spill set.

`live-across-suspend` is the count event; `loop_carried` is a promotion reason, a different concept
(a use the back edge carries into the next iteration). The two share no spelling, so `grep
live-across-suspend` and `grep loop_carried` answer different questions.

Blind spots, by construction:
  * reachability is not correctness: a rule that fires on every value would pass, and so would one
    that fires with the wrong answer, so this gate complements the pins that check behaviour, it
    does not replace them;
  * the count lines are trusted, so a rule whose counting is wrong in both directions reads as
    present;
  * the sum hides which case a kind was reached from, so a rule that fires only for one case's
    shape still passes as long as that case is a pin.

Usage:
    python3 work/tools/gates/check-live-across-suspend-reach.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, count_event_subjects, run_pins  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = ("z-inst-slot-loop-carried", "while-let-loop-suspend", "control-loop-continue-label")
RUN_ROOT = "work/log/gate-live-across-suspend-reach"
COUNT_KINDS = ("z_inst", "container", "spill")
LOOP_CARRIED_REASON = "loop_carried"
SUSPEND_LINE = re.compile(r"live-across-suspend: kind=(\w+) ")
PROMOTION_LINE = re.compile(r"local-promotion: reason=(\w+)")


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
    if promoted.get(LOOP_CARRIED_REASON, 0) == 0:
        gaps.append(f"promotion:{LOOP_CARRIED_REASON}")
    if gaps:
        problems.append(f"loop-carried criterion unreachable: no hit for {', '.join(gaps)}")
    if problems:
        sys.exit("\n".join(problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
