#!/usr/bin/env python3
"""Pin the on-demand local placement reached by the derived-address and drive-argument shapes.

The local promotion rule is an optimization: a local left in the frame still runs, so the value
assertions in the corpus cannot distinguish a working closure from one that stopped recognizing a
safe derivation. These pins make the placement counts the observable. The same-segment case must
keep every local on the stack, the cross-segment and ordinary-call cases must move theirs into the
frame, the loop pin must report `loop_carried`, and the two spawn pins must distinguish a drive
argument in the spawn's own run from one whose pointer value crossed a suspension first.

The counts are summed per case, not per zfn: a case may contain several independent shapes, and the
pin is that each side of the rule is reached somewhere in the case.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

CASES = (
    "local-derived-address-same-segment",
    "local-derived-address-cross-segment",
    "local-derived-address-loop-carried",
    "local-drive-arg-same-run",
    "local-drive-arg-cross-segment",
    "local-call-return-address",
)
RUN_ROOT = "work/log/gate-local-address-reach"
ALLOC_LINE = re.compile(r"alloc-placement: total=(\d+) stack=(\d+) frame=(\d+)")

# A case's expected aggregate placement. `same` and `drive-same` keep every local on the stack;
# `cross`, `drive-cross` and the ordinary call move them into the frame. `loop` has two locals
# (the array and the loop-switch materialization), both carried by the back edge.
EXACT = {
    "local-derived-address-same-segment": {"total": 5, "stack": 5, "frame": 0},
    "local-derived-address-cross-segment": {"total": 6, "stack": 0, "frame": 6},
    "local-derived-address-loop-carried": {"total": 2, "stack": 0, "frame": 2},
    "local-drive-arg-same-run": {"total": 1, "stack": 1, "frame": 0},
    "local-drive-arg-cross-segment": {"total": 1, "stack": 0, "frame": 1},
    "local-call-return-address": {"total": 1, "stack": 0, "frame": 1},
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
    # The reason lines are what make the loop and escape pins distinguishable from a segment
    # mismatch that happens to produce the same counts.
    if "local-promotion: reason=loop_carried" not in pins.text("local-derived-address-loop-carried"):
        faults.append("local-derived-address-loop-carried: loop_carried reason not reached")
    if "local-promotion: reason=different_segment" not in pins.text("local-derived-address-cross-segment"):
        faults.append("local-derived-address-cross-segment: different_segment reason not reached")
    if "local-promotion: reason=address_outlives_run" not in pins.text("local-call-return-address"):
        faults.append("local-call-return-address: address_outlives_run reason not reached")
    if "local-promotion: reason=different_segment" not in pins.text("local-drive-arg-cross-segment"):
        faults.append("local-drive-arg-cross-segment: different_segment reason not reached")
    if faults:
        sys.exit("local address placement broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
