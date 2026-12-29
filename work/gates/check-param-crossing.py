#!/usr/bin/env python3
"""Check the parameter passing facts against the suspension crossing that implies them.

Every multi-valued user parameter of a zfn is classified by `ParamFact.init`: a parameter with
no suspension between its `.arg` and any emitted reader is `stack` (packed into the callee's
`StackParams` tuple), and a parameter read across a suspension is `frame` (kept in `frame.params`).
The decision line is the only evidence outside the pass log, and the two classes must both stay
reachable in the corpus.

Three pins cover the three passing outcomes:
  * `zfn-debug-vars` reads `a`/`b` before the yield and `c` after it: two `crossing=none passing=stack`
    lines and one `crossed/frame` line;
  * `zfn-param-both-mutable` reads its parameter on both sides of the yield: one `crossed/frame` line;
  * `zfn-param-empty-first-spawn` declares a single-valued `Empty` parameter beside a runtime `u32`:
    only the `u32` gets a line, because `none` parameters have no `.arg` and no decision event.

The gate requires the line count per case, the implication in both directions, and that both
`stack` and `frame` occur.

Usage:
    python3 work/gates/check-param-crossing.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-param-crossing"
EXPECTED_EVENTS = {
    "zfn-debug-vars": 3,
    "zfn-param-both-mutable": 1,
    "zfn-param-empty-first-spawn": 1,
}
EVENT = re.compile(
    r"param-crossing: func=(\d+) def=(\d+) crossing=([a-z]+) passing=([a-z]+)"
)


def main() -> int:
    pins = run_pins(tuple(EXPECTED_EVENTS), RUN_ROOT, exact=True)
    pins.require_pass()
    totals = {"stack": 0, "frame": 0}
    faults: list[str] = []
    for case, expected in EXPECTED_EVENTS.items():
        log = pins.text(case)
        lines = [line for line in log.splitlines() if "param-crossing:" in line]
        if len(lines) != expected:
            faults.append(f"{case}: {len(lines)} param-crossing lines, expected {expected}")
        for line in lines:
            match = EVENT.search(line)
            if match is None:
                faults.append(f"{case}: malformed param-crossing line: {line.strip()}")
                continue
            crossing, passing_mode = match.group(3), match.group(4)
            if crossing not in ("none", "crossed"):
                faults.append(f"{case}: unknown crossing value {crossing!r}: {line.strip()}")
                continue
            if passing_mode not in ("stack", "frame"):
                faults.append(f"{case}: unknown passing value {passing_mode!r}: {line.strip()}")
                continue
            want = "stack" if crossing == "none" else "frame"
            if passing_mode != want:
                faults.append(
                    f"{case}: crossing={crossing} requires passing={want}, found {passing_mode}: {line.strip()}"
                )
            totals[passing_mode] += 1
        print(f"{case}: events={len(lines)}")
    print(f"param-crossing: stack={totals['stack']} frame={totals['frame']}")
    for passing_mode, count in totals.items():
        if count == 0:
            faults.append(f"no parameter resolved to passing={passing_mode} across the pins")
    if faults:
        sys.exit("param-crossing decision broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
