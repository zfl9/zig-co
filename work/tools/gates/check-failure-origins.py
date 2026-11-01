#!/usr/bin/env python3
"""Keep a failure's origin log and its returned cause in one helper.

`Failure` is what a diagnostic can say about a refusal, and `log.debug("failure origin=...")` is
the breadcrumb a reader of the debug transcript follows. They used to be written separately: a
site logged an origin and returned without carrying the cause, so the log named an origin the
diagnostic never learned. The user's face of that drift was an emitted-body check with no named
origin, which reads as a compiler bug the program cannot act on.

The rule this gate enforces is structural:

  * every `failure origin=` line is written by a known failure helper;
  * every such helper returns a classified `Failure` (shape or internal);
  * spawn refusal logs come from the spawn refusal helper, and the constructors return a spawn
    failure;
  * `FirstFailure.record` appears only in the body boundary (`lowerFnBody`), because nested steps
    return their cause instead of writing through a shared accumulator.

Nothing else catches a helper that logs and forgets to return the cause: both halves compile, and
the missing half only shows up when a program is refused.

Usage:
    python3 work/tools/gates/check-failure-origins.py [--file src/z_lowering.zig]
"""

import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

# Helpers that write the stable origin log and return a `Failure`. A new entry is a failure-channel
# decision, so it lands here with its family rather than by accident.
FAILURE_HELPERS = {
    "walkFailure": "shape.control_flow, no extra fields",
    "walkFailureWithFields": "shape.control_flow, log carries fields of this origin",
    "walkFailureWithTag": "shape.instruction, with the tag the message names",
    "driveFailure": "shape.drive, the @resume/@cancel family",
    "selfCheckFailure": "internal.check.emitted_body, an emitted-body verification failure",
}

# The spawn refusal is its own log spelling because its payload carries the structured cause the
# user-facing diagnostic translates. `spawnRefusal` and `spawnRefusalCause` return the failure;
# `logSpawnRefusal` is the one helper that only writes the transcript line.
SPAWN_REFUSAL_HELPERS = {
    "logSpawnRefusal": "void log",
    "spawnRefusal": "spawn failure, no structured cause",
    "spawnRefusalCause": "spawn failure, with a structured cause",
}

FN_START = re.compile(r"^\s*(?:pub\s+)?(?:inline\s+)?fn (\w+)\(")
FAILURE_LOG = 'log.debug("failure origin='
SPAWN_LOG = 'log.debug("spawn refusal: origin='
BOUNDARY_FN = "lowerFnBody"
BOUNDARY_RECORD = "first_failure.record("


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


def declared_bodies(lines, names):
    """Map each named function to its body text; a missing declaration is a gate-drift error."""
    bodies = {}
    for name in names:
        starts = [i for i, line in enumerate(lines) if FN_START.match(line) and FN_START.match(line).group(1) == name]
        if not starts:
            continue
        bodies[name] = "\n".join(lines[starts[0] : fn_body_end(lines, starts[0])])
    return bodies


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src" / "z_lowering.zig"))
    args = parser.parse_args()

    path = Path(args.file)
    lines = path.read_text().splitlines()

    problems = []
    failure_logs = 0
    spawn_logs = 0
    boundary_records = 0

    for i, line in enumerate(lines):
        if FAILURE_LOG in line:
            failure_logs += 1
            name, _ = enclosing_fn(lines, i)
            if name is None:
                problems.append(f"{path.name}:{i + 1}: failure origin log outside any function")
            elif name not in FAILURE_HELPERS:
                problems.append(
                    f"{path.name}:{i + 1}: `{name}` writes a failure origin log but is not a failure helper; "
                    f"route the site through one of {sorted(FAILURE_HELPERS)} or add the helper here with its family"
                )

        if SPAWN_LOG in line:
            spawn_logs += 1
            name, _ = enclosing_fn(lines, i)
            if name is None:
                problems.append(f"{path.name}:{i + 1}: spawn refusal log outside any function")
            elif name not in SPAWN_REFUSAL_HELPERS:
                problems.append(
                    f"{path.name}:{i + 1}: `{name}` writes a spawn refusal log but is not a registered helper"
                )

        if BOUNDARY_RECORD in line and not line.lstrip().startswith("//"):
            boundary_records += 1
            name, _ = enclosing_fn(lines, i)
            if name != BOUNDARY_FN:
                problems.append(
                    f"{path.name}:{i + 1}: `first_failure.record` outside `{BOUNDARY_FN}`; "
                    "return the Failure from the nested step and record it at the body boundary"
                )

    bodies = declared_bodies(lines, set(FAILURE_HELPERS) | set(SPAWN_REFUSAL_HELPERS))
    for name, family in FAILURE_HELPERS.items():
        if name not in bodies:
            problems.append(f"{path.name}: failure helper `{name}` is gone; update this gate")
            continue
        body = bodies[name]
        if FAILURE_LOG not in body:
            problems.append(f"{path.name}: `{name}` does not write a failure origin log")
        if "return .{ .shape" not in body and "return .{ .internal" not in body:
            problems.append(f"{path.name}: `{name}` logs a failure origin but does not return a classified Failure")

    for name in SPAWN_REFUSAL_HELPERS:
        if name not in bodies:
            problems.append(f"{path.name}: spawn refusal helper `{name}` is gone; update this gate")
            continue
        body = bodies[name]
        if name == "logSpawnRefusal":
            if SPAWN_LOG not in body:
                problems.append(f"{path.name}: `{name}` does not write the spawn refusal log")
        elif ".failure = .{ .shape = .{ .spawn" not in body:
            problems.append(f"{path.name}: `{name}` does not return a spawn Failure")

    for i, line in enumerate(lines):
        if "decline.record(" in line or "decline step=" in line:
            problems.append(
                f"{path.name}:{i + 1}: retired decline channel; return `Failure` or record through `FirstFailure` at the boundary"
            )

    if problems:
        for problem in problems:
            print(problem)
        print(
            f"failure origins: FAIL  {len(problems)} problem(s), "
            f"{failure_logs} failure origin log(s), {spawn_logs} spawn refusal log(s)"
        )
        return 1
    print(
        f"failure origins: OK  {failure_logs} failure origin log(s) in {len(FAILURE_HELPERS)} helpers, "
        f"{spawn_logs} spawn refusal log(s), {boundary_records} boundary record(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
