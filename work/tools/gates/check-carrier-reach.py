#!/usr/bin/env python3
"""Check that the loop-carried criteria stay reachable, for spill sets, pseudo-instruction slots and allocs.

The lowering decides whether a value survives a suspension by comparing linear positions, and a
loop's second iteration re-enters the same body it left, so a linear comparison alone cannot see a
read that the back edge carries. Three rules exist to close that hole and each prints a census line
when it fires: a spill set keeps the value when a use is loop-carried, a pseudo-instruction slot keeps it for
the same reason, and an alloc stays on the stack only when no use is loop-carried (the demotion
reason names the rule that decided).

All three are silent when they stop firing. Losing one is not a compile error, the frame merely
grows, and the corpus stays green -- which is exactly how the hole this rule closes survived a
full waterline before it was found. Only a run shows whether a rule was reached, so this gate runs
the pins with the pass log on and fails when any kind or the loop-carried demotion reason reports
nothing.

The pins are three cases chosen for the kinds they reach, and the census is summed across them: a
refactor may move a hit from one case to another as long as every kind is still reached somewhere.
`tests/pseudo-slot-loop-carried.zig` reaches the pseudo-instruction slot (the one kind with a single
pin, since the pseudo-instruction slot only exists for a value a loop carries),
`tests/while-let-loop-suspend.zig` reaches the container slot, and
`tests/control-loop-continue-label.zig` reaches the spill set.

Blind spots, by construction:
  * reachability is not correctness: a rule that fires on every value would pass, and so would one
    that fires with the wrong answer, so this gate complements the pins that check behaviour, it
    does not replace them;
  * the census lines are trusted, so a rule whose counting is wrong in both directions reads as
    present;
  * the sum hides which case a kind was reached from, so a rule that fires only for one case's
    shape still passes as long as that case is a pin.

Usage:
    python3 work/tools/gates/check-carrier-reach.py
"""

import os
import re
import subprocess
import sys
from pathlib import Path

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = ("pseudo-slot-loop-carried", "while-let-loop-suspend", "control-loop-continue-label")
RUN_ROOT = "work/log/gate-carrier-reach"
CARRIED_KINDS = ("pseudo", "container", "spill")
LOOP_CARRIED_REASON = "loop_carried"
CARRIED_CENSUS = re.compile(r"carried: kind=(\w+) ")
DEMOTE_CENSUS = re.compile(r"local demote: reason=(\w+)")


def run_pins() -> tuple[Path, int, str]:
    """Run every pin with the census enabled in a private log root.

    Return that run's directory, the engine's status and the tail of its output. A failed pin is
    still parsed on purpose: the census names the rule that stopped firing, which is the diagnosis
    the failure alone cannot give.
    """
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
    dirs = sorted(Path(RUN_ROOT).glob("run-tests-*"))
    if not dirs:
        sys.exit(f"no run directory under {RUN_ROOT} (did the matrix run skip the pins?)")
    return dirs[-1], run.returncode, run.stdout[-2000:]


def census_totals(run_dir: Path) -> tuple[dict[str, int], dict[str, int], bool]:
    """Sum the census over the pins, and report whether the demotion line was printed at all."""
    carried = dict.fromkeys(CARRIED_KINDS, 0)
    demoted: dict[str, int] = {}
    saw_demote = False
    for case in CASES:
        log = run_dir / f"t_{case}.c.log"
        if not log.is_file():
            sys.exit(f"missing compile log {log}")
        per_case: dict[str, int] = dict.fromkeys(CARRIED_KINDS, 0)
        for line in log.read_text(errors="replace").splitlines():
            match = CARRIED_CENSUS.search(line)
            if match is not None:
                kind = match.group(1)
                carried[kind] = carried.get(kind, 0) + 1
                per_case[kind] = per_case.get(kind, 0) + 1
                continue
            match = DEMOTE_CENSUS.search(line)
            if match is not None:
                saw_demote = True
                reason = match.group(1)
                demoted[reason] = demoted.get(reason, 0) + 1
        summary = " ".join(f"{kind}={per_case[kind]}" for kind in CARRIED_KINDS)
        print(f"{case}: {summary}")
    return carried, demoted, saw_demote


def main() -> int:
    run_dir, run_rc, run_tail = run_pins()
    carried, demoted, saw_demote = census_totals(run_dir)
    print("carried: " + " ".join(f"{kind}={carried[kind]}" for kind in CARRIED_KINDS))
    print("demote: " + " ".join(f"{reason}={count}" for reason, count in sorted(demoted.items())))
    # A pin that fails is a failure on its own, and so is a census line that stopped being printed.
    # Both are reported together with the kind counts, because a dead rule makes its own pin fail:
    # the failure alone would send a reader to the wrong place.
    problems: list[str] = []
    if run_rc != 0:
        problems.append(f"the pins did not all pass (rc={run_rc}):\n{run_tail}")
    if not saw_demote:
        problems.append("no demotion census in the pins: is the lowering still printing it?")
    gaps = [kind for kind in CARRIED_KINDS if carried[kind] == 0]
    if demoted.get(LOOP_CARRIED_REASON, 0) == 0:
        gaps.append(f"demote:{LOOP_CARRIED_REASON}")
    if gaps:
        problems.append(f"loop-carried criterion unreachable: no hit for {', '.join(gaps)}")
    if problems:
        sys.exit("\n".join(problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
