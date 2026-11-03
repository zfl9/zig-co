#!/usr/bin/env python3
"""Check that the delivery tiers stay reachable, for call results, container slots and yield values.

The emitter picks one of three tiers per call result: the value passes straight through when the
consumer is the single delivery shape, it is held in an entry-block slot when every read stays inside
the run that produces it, and it goes into the frame only when a read crosses a suspension. A value
container's slot takes the same ladder, with the container's own writes and reads deciding, and so does
a yield's resume value, which the driver writes into the task payload before dispatching: a read that
happens before the next suspension reads it in place and needs no slot, and only a read that crosses a
further suspension needs the one the resume value save fills. The tiers are an optimization, so losing one is
not a compile error: values a dropped tier carried move back into the frame, the byte census merely
reports the growth, and every other check stays green while the middle of the ladder quietly stops
existing. Which tier a program reached is only visible in a run,
so this gate reads the census the lowering prints and fails when a tier reports no slot.

Three pins carry it, one per ladder, and all run in a single engine invocation because the keyword
filter matches any of the names: `tests/zcall-result-three-tier.zig` claims all three call-result tiers,
`tests/value-container-slot-ladder.zig` claims both container tiers, and `tests/yield-slot-ladder.zig` claims
both yield tiers together with the loop shapes that make the tier decision dangerous (a value written
and read inside one iteration is safe, a read that crosses the iteration's second yield is not). The
census is summed over the lowered zfns of each case, and the per-zfn split is not asserted: a refactor may
move a slot between zfns as long as every tier is still reached somewhere in the case.

Blind spots, by construction:
  * the gate proves a tier is reachable, not that it is chosen whenever it applies, so a rule that
    kept one slot on the stack tier while sending every other one to the frame would pass;
  * it is tied to three cases, so a change that makes any case reach its tiers from different zfns
    is reported even when all the ladders are intact;
  * the census lines themselves are trusted, so a tier whose counting is wrong in both directions
    reads as present.

Usage:
    python3 work/tools/gates/check-delivery-ladder.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_census  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = ("zcall-result-three-tier", "value-container-slot-ladder", "yield-slot-ladder")
RUN_ROOT = "work/log/gate-delivery-ladder"
CALL_RESULT_TIERS = ("direct", "stack", "frame")
CONTAINER_TIERS = ("stack", "frame")
YIELD_TIERS = ("direct", "frame")
CALL_RESULT_CENSUS = re.compile(
    r"call-result-delivery: direct=(\d+) stack=(\d+) frame=(\d+)"
    r" stack_bytes=(\d+) frame_bytes=(\d+)"
)
CONTAINER_CENSUS = re.compile(r"value-container-placement: stack=(\d+) frame=(\d+)")
YIELD_CENSUS = re.compile(r"yield-value-placement: direct=(\d+) frame=(\d+)")


def census_totals(pins, case: str, pattern: re.Pattern, tiers: int) -> list[int]:
    """Sum one case's census line, failing when the line the gate depends on was not printed."""
    totals, seen = sum_census(pins.text(case), pattern, tiers)
    if not seen:
        sys.exit(f"no census in the pins for {case}: is the lowering still printing it?")
    return totals


def main() -> int:
    pins = run_pins(CASES, RUN_ROOT)
    pins.require_pass()
    gaps: list[str] = []
    for case, pattern, names in (
        (CASES[0], CALL_RESULT_CENSUS, CALL_RESULT_TIERS),
        (CASES[1], CONTAINER_CENSUS, CONTAINER_TIERS),
        (CASES[2], YIELD_CENSUS, YIELD_TIERS),
    ):
        totals = census_totals(pins, case, pattern, len(names))
        summary = " ".join(f"{name}={count}" for name, count in zip(names, totals))
        print(f"{case}: {summary} total={sum(totals)}")
        gaps += [f"{case}:{name}" for name, count in zip(names, totals) if count == 0]
    if gaps:
        sys.exit(f"delivery ladder gap: no slot reached {', '.join(gaps)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
