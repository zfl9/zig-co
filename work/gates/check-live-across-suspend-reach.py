#!/usr/bin/env python3
"""Check that loop-carried crossings stay reachable across placement rules.

Runs the pin cases with lowering logs enabled and requires `live-across-suspend` hits for all four
count kinds (z instruction slot, block parameter, register value, alloc) plus the `crosses_suspend`
promotion reason. Counts are summed across the pins; placement correctness is covered by the
structural gates and value pins.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, count_event_subjects, run_pins  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = (
    "z-instruction-slot-loop-carried",
    "while-let-loop-suspend",
    "control-loop-continue-label",
    "loop-switch-head-placement",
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
