#!/usr/bin/env python3
"""Check that every delivery keeps all of its placements reachable, for call results, container slots
and resume values.

The emitter places each call result in one of three places: the consumer's own location when a single
consumer is a delivery shape (`direct`), an entry-zone stack slot when every read stays inside the run
that produces the value (`stack`), and a frame slot when a read crosses a suspension (`frame`). A
value container's slot takes the same placements, with the container's own writes and reads deciding
-- it has no direct placement, because the `br` that delivers into the container writes the slot
itself -- and so does a yield's resume value, which the driver writes into the task payload before
dispatching: a read that happens before the next suspension reads it in place and needs no slot
(`direct`), and only a read that crosses a further suspension needs the one the resume value save
fills (`frame`). The placements are an optimization, so losing one is not a compile error: values a
dropped placement carried move back into the frame, the byte count merely reports the growth, and
every other check stays green while the middle placement quietly stops existing. Which placements a
program reached is only visible in a run, so this gate reads the counts the lowering prints and fails
when a placement reports no slot.

Three pins carry it, one per delivery, and all run in a single engine invocation because the keyword
filter matches any of the names: `tests/zcall-result-placement.zig` claims all three call-result
placements, `tests/value-container-placement.zig` claims both container placements, and
`tests/resume-value-placement.zig` claims both resume-value placements together with the loop shapes that
make the decision dangerous (a value written and read inside one iteration is safe, a read that
crosses the iteration's second yield is not). The counts are summed over the lowered zfns of each
case, and the per-zfn split is not asserted: a refactor may move a slot between zfns as long as every
placement is still reached somewhere in the case.

Blind spots, by construction:
  * the gate proves a placement is reachable, not that it is chosen whenever it applies, so a rule
    that kept one slot on the stack placement while sending every other one to the frame would pass;
  * it is tied to three cases, so a change that makes any case reach its placements from different
    zfns is reported even when all three deliveries are intact;
  * the count lines themselves are trusted, so a placement whose counting is wrong in both
    directions reads as present.

Usage:
    python3 work/tools/gates/check-placement-reach.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = ("zcall-result-placement", "value-container-placement", "resume-value-placement")
RUN_ROOT = "work/log/gate-placement-reach"
CALL_RESULT_PLACEMENTS = ("direct", "stack", "frame")
CONTAINER_PLACEMENTS = ("stack", "frame")
RESUME_VALUE_PLACEMENTS = ("direct", "frame")
CALL_RESULT_LINE = re.compile(
    r"call-result-placement: total=\d+ direct=(\d+) stack=(\d+) frame=(\d+)"
    r" direct_bytes=\d+ stack_bytes=\d+ frame_bytes=\d+"
)
CONTAINER_LINE = re.compile(r"value-container-placement: total=\d+ stack=(\d+) frame=(\d+)")
RESUME_VALUE_LINE = re.compile(r"resume-value-placement: total=\d+ direct=(\d+) frame=(\d+)")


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
    for case, pattern, names in (
        (CASES[0], CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS),
        (CASES[1], CONTAINER_LINE, CONTAINER_PLACEMENTS),
        (CASES[2], RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS),
    ):
        totals = count_totals(pins, case, pattern, len(names))
        summary = " ".join(f"{name}={count}" for name, count in zip(names, totals))
        print(f"{case}: {summary} total={sum(totals)}")
        gaps += [f"{case}:{name}" for name, count in zip(names, totals) if count == 0]
    if gaps:
        sys.exit(f"placement gap: no slot reached {', '.join(gaps)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
