#!/usr/bin/env python3
"""Check that every station delivery tier is still exercised by the case that claims all three.

The emitter picks one of three tiers per station result: the value passes straight through when the
consumer is the single delivery shape, it is held in an entry-block slot when every read stays inside
the run that produces it, and it goes into the frame only when a read crosses a suspension. The tiers
are an optimization, so losing one is not a compile error: deleting the stack tier moves its slots
back into the frame, the byte census merely reports the growth, and every other check stays green
while the middle of the ladder quietly stops existing. Which tier a program reached is only visible in
a run, so this gate reads the census the lowering prints and fails when a tier reports no station.

`tests/zcall-result-three-tier.zig` is written to reach all three, and the gate runs that case and
sums the census lines over its actors. The count per actor is not asserted: a refactor may move a
station between actors as long as every tier is still reached somewhere in the case.

Blind spots, by construction:
  * the gate proves a tier is reachable, not that it is chosen whenever it applies, so a rule that
    kept one station on the stack tier while sending every other one to the frame would pass;
  * it is tied to one case, so a change that makes that case reach its tiers from different actors
    is reported even when the ladder is intact;
  * the census line itself is trusted, so a tier whose counting is wrong in both directions reads as
    present.

Usage:
    python3 work/tools/check-delivery-ladder.py
"""

import os
import re
import subprocess
import sys
from pathlib import Path

CASE = "zcall-result-three-tier"
RUN_ROOT = "work/log/gate-delivery-ladder"
TIERS = ("direct", "stack", "frame")
CENSUS = re.compile(
    r"flat cfg station delivery: direct=(\d+) stack=(\d+) frame=(\d+)"
    r" stack_bytes=(\d+) frame_bytes=(\d+)"
)


def run_case() -> Path:
    """Run the case with the census enabled in a private log root, and return its compile log."""
    flags = os.environ.get("ZIG_CO_ZFLAGS", "")
    env = dict(
        os.environ,
        ZIG_CO_ZFLAGS=f"{flags} --debug-log z_lower".strip(),
        ZIG_CO_RUN_ROOT=RUN_ROOT,
    )
    run = subprocess.run(
        ["./work/run-tests.sh", CASE], env=env, capture_output=True, text=True, errors="replace"
    )
    if run.returncode != 0:
        sys.exit(f"{CASE} did not pass (rc={run.returncode}):\n{run.stdout[-2000:]}")
    dirs = sorted(Path(RUN_ROOT).glob("run-tests-*"))
    if not dirs:
        sys.exit(f"no run directory under {RUN_ROOT} (did the matrix run skip {CASE}?)")
    return dirs[-1] / f"t_{CASE}.c.log"


def main() -> int:
    log = run_case()
    if not log.is_file():
        sys.exit(f"missing compile log {log}")
    counts = [0] * len(TIERS)
    for line in log.read_text(errors="replace").splitlines():
        match = CENSUS.search(line)
        if match is None:
            continue
        for index, group in enumerate(match.groups()[: len(TIERS)]):
            counts[index] += int(group)
    if sum(counts) == 0:
        sys.exit(f"no delivery census in {log}: is the lowering still printing it?")
    summary = " ".join(f"{name}={count}" for name, count in zip(TIERS, counts))
    lost = [name for name, count in zip(TIERS, counts) if count == 0]
    if lost:
        sys.exit(f"delivery ladder gap: {summary} -- no station reached {', '.join(lost)}")
    print(f"delivery ladder: {summary} stations={sum(counts)} (case {CASE})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
