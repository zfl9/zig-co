#!/usr/bin/env python3
"""Keep the pass's two refusal channels in step: a `decline step=` log and the `Decline` it records.

`Decline` is what a diagnostic can say about a refusal, and `log.debug("decline step=...")` is the
breadcrumb a reader of the debug transcript follows. They used to be written separately: a site
logged the step and returned without recording the cause, so the log named a step the diagnostic
never learned. The user's face of that drift was `internal compiler error ... the body walk declined
without naming a step`, which is a compiler bug report the program cannot act on -- and the sites
that produced it were ordinary refusals, not corner cases.

The rule this gate enforces is structural: every `decline step=` line in `src/z_lowering.zig` is
written by a decline helper, and every decline helper records the cause. A new refusal site therefore has to
pick a helper (or add one to the allowlist here), which is the moment to decide which family the
refusal belongs to -- shape (`unsupported_control_flow`, `drive`, `unsupported_instruction`) or
internal check (`internal.check`). Nothing else catches a helper that logs and forgets to record:
both halves compile, and the missing half only shows up when a program is refused.

Usage:
    python3 work/tools/gates/check-decline-helpers.py [--file src/z_lowering.zig]
"""
import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

# The functions allowed to write a `decline step=` line, keyed by the family each one records. A new
# entry is a new channel decision, so it lands here with its reason rather than by accident.
DECLINE_HELPERS = {
    "declineAtWalkStep": "shape.unsupported_control_flow, no extra fields",
    "declineAtWalkStepWithFields": "shape.unsupported_control_flow, log carries fields of this step",
    "declineAtWalkStepWithTag": "shape.unsupported_instruction, with the tag the message names",
    "declineAtDriveStep": "shape.drive, the @resume/@cancel family",
    "declineAtDriveSkip": "shape.drive, the end-of-loop skip summary",
    "declineSelfCheck": "internal.check.emitted_body, an emitted-body verification failure",
}

FN_START = re.compile(r"^\s*fn (\w+)\(")
STEP_LOG = 'log.debug("decline step='


def enclosing_fn(lines, index):
    """Name of the nearest `fn` declaration above `index` (the pass has no nested functions)."""
    for i in range(index, -1, -1):
        m = FN_START.match(lines[i])
        if m:
            return m.group(1), i
    return None, None


def fn_body_end(lines, start):
    """First line after `start` that begins another declaration at the same or lower indentation."""
    indent = len(lines[start]) - len(lines[start].lstrip())
    for i in range(start + 1, len(lines)):
        if not lines[i].strip():
            continue
        cur = len(lines[i]) - len(lines[i].lstrip())
        if cur <= indent and re.match(r"^\s*(?:pub )?fn |^\s*const \w+ = |^\s*\}\s*$", lines[i]):
            return i
    return len(lines)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src" / "z_lowering.zig"))
    args = parser.parse_args()

    path = Path(args.file)
    lines = path.read_text().splitlines()

    problems = []
    logs = 0
    for i, line in enumerate(lines):
        if STEP_LOG not in line:
            continue
        logs += 1
        if line.lstrip().startswith("#") or line.lstrip().startswith('"""'):
            continue
        name, start = enclosing_fn(lines, i)
        if name is None:
            problems.append(f"{path.name}:{i + 1}: decline step log outside any function")
        elif name not in DECLINE_HELPERS:
            problems.append(
                f"{path.name}:{i + 1}: `{name}` writes a decline step log but is not a decline helper; "
                f"route the site through one of {sorted(DECLINE_HELPERS)} or add the helper here with its family"
            )

    # A helper that logs without recording is the drift this gate exists for: the log says why, the
    # diagnostic cannot.
    for name in DECLINE_HELPERS:
        starts = [i for i, line in enumerate(lines) if FN_START.match(line) and FN_START.match(line).group(1) == name]
        if not starts:
            problems.append(f"{path.name}: decline helper `{name}` is gone; update this gate")
            continue
        for start in starts:
            end = fn_body_end(lines, start)
            body = "\n".join(lines[start:end])
            if STEP_LOG not in body:
                problems.append(f"{path.name}:{start + 1}: `{name}` does not write a decline step log")
            if "decline.record(" not in body:
                problems.append(f"{path.name}:{start + 1}: `{name}` logs a decline step but never records a cause")

    # The verify detail lines that sit beside a recorded cause (verify-operand/verify-store/verify-place) are
    # not steps: they describe a check, and a step that names a check is the drift this family split
    # removed. A `decline step=verify-...` line would be caught by the loop above only if it moved
    # into a helper; naming the shape here keeps the detail lines detail lines wherever they live.
    for i, line in enumerate(lines):
        if 'decline step=verify-' in line:
            problems.append(
                f"{path.name}:{i + 1}: a verify detail line is being logged as a decline step; "
                "the check name belongs in a `verify-*` line, not in a step"
            )

    if problems:
        for p in problems:
            print(p)
        print(f"decline helpers: FAIL  {len(problems)} problem(s), {logs} decline step log(s)")
        return 1
    print(f"decline helpers: OK  {logs} decline step log(s) in {len(DECLINE_HELPERS)} helpers")
    return 0


if __name__ == "__main__":
    sys.exit(main())
