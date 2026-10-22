#!/usr/bin/env python3
"""Check that the operand audit still runs, and that it reports no disagreement.

The lowering reads an instruction's operands through its own walk, and that answer decides
promotion, liveness and spill. The audit asks a second opinion -- the upstream printer, which
enumerates the operands of a tag from its own table -- and reports every reference the printer
renders that the walk answers it does not hold (see `auditPrintedOperands`).

The audit is opt-in (ZIG_CO_AUDIT_AIR_OPERANDS) because rendering every instruction is not free,
which makes it silent in one extra way: with the switch off, a compile produces no audit lines and
every counter reads zero. Only a run shows whether it was reached, so this gate turns the switch on
for the pins and fails when a pin produced no audit completion, when the coverage is zero, or when
any counter is non-zero.

The pins are five cases chosen for the tags they reach, and the count is summed across them: 10
audit completions over 857 instructions when this gate was written. A pin that stops reaching the
audit is a failure even when the others still do, because the coverage claim is per case.

Blind spots, by construction:
  * the audit reports one direction only (rendered but not reported); a walk that over-reads is
    conservative for these rules -- it grows the frame rather than miscompiling -- so it is not
    reported;
  * the container family is out of scope: rendering a container walks the body the pass rewrites,
    and that segfaulted the compiler, so its operands are covered by the container criteria instead;
  * `br` and `repeat` are out of scope: their rendering prints a body or loop target as a bare
    index, which is not an operand list;
  * the audit trusts the printer's table. Most of it is upstream code -- this fork changed the
    scalar select arm and added the arms for the ten z tags -- so the second opinion is a
    different implementation of the same question ("which references does this tag hold?"), not
    an independent one: a printer that is wrong in the same direction as the walk reads as
    agreement. That gap is widest exactly where it matters most, because the z-tag arms are the
    ones this fork wrote; what they can still catch is the walk and the printer drifting apart.
    The audit is therefore a cross-check of two tables, not a proof that either is right.

Usage:
    python3 work/tools/check-operand-audit.py
"""

import os
import re
import subprocess
import sys
from pathlib import Path

# The engine OR-matches keywords, so all pins run in one invocation and share one log root.
CASES = (
    "pseudo-slot-loop-carried",
    "while-let-loop-suspend",
    "control-loop-continue-label",
    "zcall-multi-sites",
    "switch-yield-cross",
    # The spawn prologue's `init` hook call, with its arguments evaluated at the spawn site and
    # its receiver computed from the head. Pinned because that call is emitted by the pass
    # itself, so nothing else in the suite would notice the walk losing track of it.
    "spawn-ctx-init-runtime-args",
)
RUN_ROOT = "work/log/gate-operand-audit"
# How many disagreement lines are quoted per pin; the counts are always printed in full.
NAMED_LIMIT = 3
AUDIT_RUN = re.compile(r"no disagreement over (\d+) instruction")
MISS = re.compile(r"printer renders \S+ reading %\d+ but the walk does not report it")
PAST_AIR = re.compile(r"printer renders \S+ as %\d+, past the \d+ air instruction")
AIR_CHANGED = re.compile(r"air changed under the audit")
SUMMARY = re.compile(r"(\d+) rendered reference\(s\) not reported by the walk, (\d+) past the air")


class Pin:
    """One pin's audit accounting: what ran, what it disagreed about, and a bounded sample."""

    def __init__(self, case: str) -> None:
        self.case = case
        self.audits = 0
        self.insts = 0
        self.misses = 0
        self.past_air = 0
        self.changed = 0
        self.summary_misses = 0
        self.summary_past_air = 0
        self.samples: list[str] = []

    def note(self, line: str) -> None:
        """Account for one audit line, quoting the first few disagreements."""
        match = AUDIT_RUN.search(line)
        if match is not None:
            self.audits += 1
            self.insts += int(match.group(1))
            return
        in_air = PAST_AIR.search(line) is not None
        if MISS.search(line) is not None or in_air or AIR_CHANGED.search(line) is not None:
            if in_air:
                self.past_air += 1
            elif MISS.search(line) is not None:
                self.misses += 1
            else:
                self.changed += 1
            if len(self.samples) < NAMED_LIMIT:
                self.samples.append(line.split("audit: ", 1)[-1].strip())
            return
        match = SUMMARY.search(line)
        if match is not None:
            self.summary_misses += int(match.group(1))
            self.summary_past_air += int(match.group(2))

    def problems(self) -> list[str]:
        """The reasons this pin cannot pass, with the audit's own accounting checked too."""
        found = [
            f"{self.case}: {self.misses} miss(es), {self.past_air} past the air, {self.changed} air change(s)"
        ]
        hidden = self.misses + self.past_air + self.changed
        if hidden > len(self.samples):
            extra = hidden - len(self.samples)
            found.append(f"    ... and {extra} more")
        found.extend(f"    {sample}" for sample in self.samples)
        # The per-line counts and the summary the audit prints are the same events, so a mismatch
        # means the audit's own accounting is wrong even when both read zero.
        if self.summary_misses != self.misses or self.summary_past_air != self.past_air:
            found.append(
                f"{self.case}: summary says {self.summary_misses} miss(es), {self.summary_past_air} past the air"
            )
        return found


def run_pins() -> tuple[Path, int, str]:
    """Run every pin with the audit enabled in a private log root.

    Return that run's directory, the engine's status and the tail of its output. A failed pin is
    still parsed on purpose: the audit names the reference it disagrees about, which is the
    diagnosis the failure alone cannot give.
    """
    flags = os.environ.get("ZIG_CO_ZFLAGS", "")
    env = dict(
        os.environ,
        ZIG_CO_AUDIT_AIR_OPERANDS="1",
        ZIG_CO_ZFLAGS=f"{flags} --debug-log z_lower".strip(),
        ZIG_CO_RUN_ROOT=RUN_ROOT,
    )
    run = subprocess.run(
        ["./work/run-tests.sh", *CASES], env=env, capture_output=True, text=True, errors="replace"
    )
    dirs = sorted(Path(RUN_ROOT).glob("run-tests-*"))
    if not dirs:
        sys.exit(f"no run directory under {RUN_ROOT} (did the matrix run skip the pins?)")
    return dirs[-1], run.returncode, run.stdout[-2000:]


def audit_totals(run_dir: Path) -> list[Pin]:
    """Read the audit lines of every pin, stopping when a compile log is missing."""
    pins: list[Pin] = []
    for case in CASES:
        log = run_dir / f"t_{case}.c.log"
        if not log.is_file():
            sys.exit(f"missing compile log {log}")
        pin = Pin(case)
        for line in log.read_text(errors="replace").splitlines():
            pin.note(line)
        pins.append(pin)
        print(f"{case}: audits={pin.audits} insts={pin.insts}")
    return pins


def main() -> int:
    run_dir, run_rc, run_tail = run_pins()
    pins = audit_totals(run_dir)
    print(f"coverage: {sum(pin.insts for pin in pins)} instruction(s) over {len(pins)} pin(s)")
    # A pin that fails is a failure on its own, and so is a pin whose audit never ran. Both are
    # reported together with the coverage, because a disabled audit makes the counters read zero:
    # the failure alone would send a reader to the wrong place.
    problems: list[str] = []
    if run_rc != 0:
        problems.append(f"the pins did not all pass (rc={run_rc}):\n{run_tail}")
    problems.extend(source for pin in pins if pin.misses or pin.past_air or pin.changed for source in pin.problems())
    silent = [pin.case for pin in pins if pin.audits == 0]
    if silent:
        problems.append(f"no audit ran for {', '.join(silent)}: is ZIG_CO_AUDIT_AIR_OPERANDS still honoured?")
    if sum(pin.insts for pin in pins) == 0:
        problems.append("the audit covered no instruction at all")
    if problems:
        sys.exit("\n".join(problems))
    return 0


if __name__ == "__main__":
    sys.exit(main())
