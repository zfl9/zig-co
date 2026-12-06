"""Run the corpus pins a gate depends on, and read what they printed.

Four gates assert that a lowering rule is *reached*: a spill set keeps a loop-carried value, a call
result lands on a delivery placement, a resume dispatches through a switch. Whether a rule fired is
only visible in the pass log of a real run, so each gate runs a handful of pins through the engine the
corpus uses, with the count lines enabled, and fails when the line that rule prints never appears.
Several shape gates (`zcall-frame-transfer`, `zcall-pc-store`, `zcall-tail-cancel`) use the same
runner for an assertion in the pre-optimization IR rather than a count line; only the scaffolding is
shared.

The rules differ per gate. Everything around them does not: a private run root, the engine
invocation with a small slot count, finding the run directory it just created, locating a pin's
compile log, summing a count line. That scaffolding was copied into each gate, which meant a change
to the engine's CLI or its log layout had to be found five times -- and a gate whose scaffolding
drifted would fail for a reason that has nothing to do with the compiler.
"""

from __future__ import annotations

import dataclasses
import os
import pathlib
import re
import subprocess
import sys

from repo import REPO_ROOT, anchor

# A small slot count on purpose: these gates run a handful of pins, and the gate runner already runs
# several gates at once. Asking for the engine default would put every pin of every concurrent gate
# in flight and oversubscribe the box; under that load a compile can be killed and its verdict lost,
# which reads as a pin failure that is not one. A quarter of the cores under the pool's own bounds
# (work/gates.sh) keeps the inner and the outer layer in proportion on a machine of any size. The
# count must be the same one `nproc` reports: a cpuset-limited run may expose fewer CPUs than
# `os.cpu_count()` names, and the two layers would then disagree about the machine they share.
CPU_COUNT = (
    len(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else (os.cpu_count() or 1)
)
JOBS = max(2, min(4, CPU_COUNT // 4))


@dataclasses.dataclass(frozen=True)
class Pins:
    """One engine run over a set of pins."""

    run_dir: pathlib.Path
    rc: int
    output: str

    def require_pass(self) -> None:
        """Exit when the pins did not all pass, quoting the engine's tail."""
        if self.rc != 0:
            sys.exit(f"the pins did not all pass (rc={self.rc}):\n{self.output[-2000:]}")

    def text(self, case: str) -> str:
        """The compile log of one pin, which is where the count lines land."""
        log = self.run_dir / f"t_{case}.c.log"
        if not log.is_file():
            sys.exit(f"missing compile log {log}")
        return log.read_text(errors="replace")


def run_pins(
    cases: tuple[str, ...],
    run_root: str,
    extra_flags: str = "--debug-log z_lowering",
    extra_env: dict[str, str] | None = None,
    exact: bool = False,
) -> Pins:
    """Run every pin with the count lines enabled in a private log root, and return that run.

    A failed pin is still returned, not raised: the counts name the rule that stopped firing, which
    is the diagnosis the failure alone cannot give. Callers that only care about pass/fail call
    require_pass themselves.

    `exact` selects the named pins through a one-row-per-case plan instead of the engine's keyword
    filter. The filter is an OR of substrings, so a pin whose name contains another's (`foo` and
    `foo-panics`) pulls in the longer one and the run's total stops matching what the caller
    counts; a caller that requires an exact set must not depend on the corpus never gaining such
    a pair.
    """
    root = anchor(run_root)
    root.mkdir(parents=True, exist_ok=True)
    plan = ""
    if exact:
        plan_path = root / "pins-plan.tsv"
        plan_path.write_text(
            "# case\tunit_path\tunit\trun_arg\n"
            + "".join(f"{case}\ttests/{case}.zig\t{case}\t-\n" for case in cases)
        )
        plan = str(plan_path)
    inherited = os.environ.get("ZIG_CO_ZFLAGS", "")
    env = dict(extra_env or {})
    env.update(
        ZIG_CO_RUN_ROOT=str(root),
        ZIG_CO_ZFLAGS=f"{inherited} {extra_flags}".strip(),
        # The pins run inside a gate, which runs inside the gates pool: this run shares the caches
        # with the siblings that started it, so it must not clear or trim them (run.sh's compiler
        # stamp would otherwise wipe the global cache mid-pool right after every full rebuild).
        ZIG_CO_CACHE_KEEP="1",
        # Without a plan the engine compiles one file per unit and keeps per-case compile logs;
        # `exact` supplies one legacy unit per pin, which keeps that log shape.
        ZIG_CO_SUITE_DIR="tests",
        ZIG_CO_SUITE_MODE="forward",
        ZIG_CO_SUITE_PLAN=plan,
    )
    run = subprocess.run(
        [str(REPO_ROOT / "work/run.sh"), f"-j{JOBS}", *cases],
        cwd=REPO_ROOT,
        env={**os.environ, **env},
        capture_output=True,
        text=True,
        errors="replace",
    )
    # The summary line is what proves *this* run happened and ran the pins asked for. Without it a
    # run that failed before the engine reached the corpus (a stale compiler, a lock, a misspelled
    # case) would leave the previous run's directory as the newest one, and the gate would read old
    # evidence and pass: the failure mode is a green gate over a compiler nobody measured.
    expected = f"(total={len(cases)})"
    if "==== tests summary ====" not in run.stdout or expected not in run.stdout:
        sys.exit(
            "the engine did not run the pins "
            f"(wanted a summary ending in {expected}, rc={run.returncode}):\n{run.stdout[-2000:]}"
        )
    runs = sorted(path for path in root.glob("run-tests-*") if path.is_dir())
    if not runs:
        sys.exit(f"no run directory under {root} (did the matrix skip the pins?)")
    return Pins(run_dir=runs[-1], rc=run.returncode, output=run.stdout)


def sum_event_fields(text: str, pattern: re.Pattern[str], groups: int) -> tuple[list[int], bool]:
    """Sum the integer fields of one log event over a compile log.

    Returns the per-field totals and whether the line was printed at all. The second value is what
    keeps a silently removed count line from reading as a zero that the caller then blames on the
    compiler: a gate that depends on the line must fail on `seen is False`, not on the totals.
    """
    totals = [0] * groups
    seen = False
    for line in text.splitlines():
        match = pattern.search(line)
        if match is None:
            continue
        seen = True
        for index in range(groups):
            totals[index] += int(match.group(index + 1))
    return totals, seen


def count_event_subjects(text: str, pattern: re.Pattern[str]) -> tuple[dict[str, int], bool]:
    """Count an event line that names its subject in the first group, e.g. `kind=register_value`.

    The name is data, not a fixed field list: a rule may report more kinds than the gate asserts on,
    and a refactor may move a hit between cases as long as every kind is still reached somewhere.
    """
    counts: dict[str, int] = {}
    seen = False
    for line in text.splitlines():
        match = pattern.search(line)
        if match is None:
            continue
        seen = True
        name = match.group(1)
        counts[name] = counts.get(name, 0) + 1
    return counts, seen
