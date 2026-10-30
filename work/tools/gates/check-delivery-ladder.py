#!/usr/bin/env python3
"""Check that the delivery tiers stay reachable, for call results, container slots and yield values.

The emitter picks one of three tiers per call result: the value passes straight through when the
consumer is the single delivery shape, it is held in an entry-block slot when every read stays inside
the run that produces it, and it goes into the frame only when a read crosses a suspension. A value
container's slot takes the same ladder, with the container's own writes and reads deciding, and so does
a yield's resume value, which the driver writes into the task payload before dispatching: a read that
happens before the next suspension reads it in place and needs no slot, and only a read that crosses a
further suspension needs the one the rejoin arm fills. The tiers are an optimization, so losing one is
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

import os
import re
import subprocess
import sys
from pathlib import Path

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = ("zcall-result-three-tier", "value-container-slot-ladder", "yield-slot-ladder")
RUN_ROOT = "work/log/gate-delivery-ladder"
CALL_RESULT_TIERS = ("direct", "stack", "frame")
CONTAINER_TIERS = ("stack", "frame")
YIELD_TIERS = ("direct", "frame")
CALL_RESULT_CENSUS = re.compile(
    r"call result delivery: direct=(\d+) stack=(\d+) frame=(\d+)"
    r" stack_bytes=(\d+) frame_bytes=(\d+)"
)
CONTAINER_CENSUS = re.compile(r"value container placement: stack=(\d+) frame=(\d+)")
YIELD_CENSUS = re.compile(r"yield value placement: direct=(\d+) frame=(\d+)")


def run_pins() -> Path:
    """Run every pin with the census enabled in a private log root, and return that run's directory."""
    flags = os.environ.get("ZIG_CO_ZFLAGS", "")
    env = dict(
        os.environ,
        ZIG_CO_ZFLAGS=f"{flags} --debug-log z_lowering".strip(),
        ZIG_CO_RUN_ROOT=RUN_ROOT,
    )
    run = subprocess.run(
    # A small slot count on purpose: these gates run a handful of pins, and the gate runner
    # already runs several gates at once. Asking for the engine default (16) here would put every
    # pin of every concurrent gate in flight and oversubscribe the box -- under that load a compile
    # can be killed and its verdict is lost, which reads as a pin failure that is not one.
        ["./work/run-tests.sh", "-j3", *CASES], env=env, capture_output=True, text=True, errors="replace"
    )
    if run.returncode != 0:
        sys.exit(f"the pins did not all pass (rc={run.returncode}):\n{run.stdout[-2000:]}")
    dirs = sorted(Path(RUN_ROOT).glob("run-tests-*"))
    if not dirs:
        sys.exit(f"no run directory under {RUN_ROOT} (did the matrix run skip the pins?)")
    return dirs[-1]


def census_totals(log: Path, pattern: re.Pattern, tiers: int) -> list[int]:
    """Sum one case's census lines, failing when the line the gate depends on was not printed."""
    if not log.is_file():
        sys.exit(f"missing compile log {log}")
    totals = [0] * tiers
    seen = False
    for line in log.read_text(errors="replace").splitlines():
        match = pattern.search(line)
        if match is None:
            continue
        seen = True
        for index, group in enumerate(match.groups()[:tiers]):
            totals[index] += int(group)
    if not seen:
        sys.exit(f"no census in {log}: is the lowering still printing it?")
    return totals


def main() -> int:
    run_dir = run_pins()
    gaps: list[str] = []
    for case, pattern, names in (
        (CASES[0], CALL_RESULT_CENSUS, CALL_RESULT_TIERS),
        (CASES[1], CONTAINER_CENSUS, CONTAINER_TIERS),
        (CASES[2], YIELD_CENSUS, YIELD_TIERS),
    ):
        totals = census_totals(run_dir / f"t_{case}.c.log", pattern, len(names))
        summary = " ".join(f"{name}={count}" for name, count in zip(names, totals))
        print(f"{case}: {summary} total={sum(totals)}")
        gaps += [f"{case}:{name}" for name, count in zip(names, totals) if count == 0]
    if gaps:
        sys.exit(f"delivery ladder gap: no slot reached {', '.join(gaps)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
