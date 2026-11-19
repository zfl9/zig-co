#!/usr/bin/env python3
"""Keep a failure's origin log and its returned cause in one helper.

`Failure` is what a diagnostic can say about a refusal, and `log.debug("failure: ...")` is
the breadcrumb a reader of the debug transcript follows. If a site writes one without the other,
the log names an origin the diagnostic never learns, and the user's face of that drift is an
emitted-body check with no named origin.

The rule this gate enforces is structural:

  * every `failure:` line is written by a known failure helper;
  * every such helper returns a classified `Failure` (shape or internal);
  * spawn refusal logs come from the spawn refusal helper, and that helper returns a spawn
    failure;
  * the first cause is a local `?Failure`; only the body boundary and the drive/spawn loops record
    it with `if (first_failure == null)`, because nested steps return their cause instead of writing
    through a shared accumulator.

Nothing else catches a helper that logs and forgets to return the cause: both halves compile, and
the missing half only shows up when a program is refused.

Usage:
    python3 work/tools/gates/check-failure-origins.py [--file src/z_lowering.zig]
"""

import argparse
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError  # noqa: E402

# Helpers that write the origin log and return a `Failure`. A new entry is a failure-channel
# decision, so it lands here with its family rather than by accident. The family text is the one
# `docs/failure-handling.md` documents: a helper's return is what decides who is told to act.
FAILURE_HELPERS = {
    "decodeAirFailure": "internal.decode.air, a read of the body did not hold",
    "decodeAirFailureFmt": "internal.decode.air, log carries fields of this origin",
    "decodeCalleeFailure": "internal.decode.callee, the callee a zcall names could not be read",
    "instructionFailure": "shape.instruction, with the tag the message names",
    "decodeDriveFailure": "internal.decode.drive, the @resume/@cancel family",
    "emittedBodyFailure": "internal.check.emitted_body, an emitted-body verification failure",
}

# The spawn refusal is its own log spelling because one refusal carries the structured size the
# user-facing diagnostic translates and every other one is a failed read of Sema's parts.
# `spawnRefusal` writes that line and returns the failure; there is no separate log-only helper.
SPAWN_REFUSAL_HELPERS = {
    "spawnRefusal": "spawn refusal: shape.spawn with the frame size or alignment, or internal.decode.spawn",
}

FAILURE_LOG = 'log.debug("failure:'
SPAWN_LOG = 'log.debug("spawn-refusal:'
# The body boundary and the two expansion loops keep a local first cause while they skip failed
# sites; only those call sites own the accumulator. Both expansion loops are named `expand`, so the
# registry keys on the owning file too: a bare `expand` would admit a first cause in either loop
# (and any future function of that name) without proving the other one still records its own.
FIRST_CAUSE_FNS = {
    ("Pass.zig", "lowerFnBody"),
    ("TaskDrive.zig", "expand"),
    ("TaskSpawn.zig", "expand"),
}
FIRST_CAUSE = "if (first_failure == null) first_failure = failure;"
EXPECTED_FIRST_CAUSES = 5


def innermost_function(record, offset):
    """Return the innermost function whose body holds this byte offset, or None.

    Innermost rather than nearest-preceding: the pass keeps most of its code as methods of a
    namespace struct, so a rule that walks back to the nearest `fn` line at any indent names the
    namespace's first method for every site after it, and a rule anchored at column 0 sees only the
    free functions. The smallest enclosing body span is the scope a line actually runs in.
    """
    best = None
    for function in record["functions"]:
        span = function["body_span"]
        if span["start"] <= offset < span["end"]:
            if best is None or (span["end"] - span["start"]) < (
                best["body_span"]["end"] - best["body_span"]["start"]
            ):
                allowed = function
                best = allowed
    return best


def declared_bodies(record, source, names):
    """Map each named function to its body text; a missing declaration is a gate-drift error."""
    bodies = {}
    for name in names:
        matches = [
            function for function in record["functions"] if function["name"] == name
        ]
        if len(matches) != 1:
            continue
        bodies[name] = source.slice(matches[0]["body_span"])
    return bodies


def source_offset(lines, index):
    """Return the byte offset of the start of one line."""
    return sum(len(line.encode("utf-8")) + 1 for line in lines[:index])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src" / "z_lowering.zig"))
    args = parser.parse_args()

    path = Path(args.file)
    try:
        source_set = lowering_sources.load(path)
    except SourceAstError as error:
        print(f"failure origins: FAIL  {error}")
        return 1
    record = source_set.record
    source = source_set.source
    lines = source.text.splitlines()

    def where(index: int) -> str:
        origin_path, origin_line = source_set.origin(source_offset(lines, index))
        return f"{origin_path.name}:{origin_line}"

    problems = []
    failure_logs = 0
    spawn_logs = 0
    first_causes = 0
    first_cause_fns = set()

    for i, line in enumerate(lines):
        if FAILURE_LOG in line:
            failure_logs += 1
            enclosing = innermost_function(record, source_offset(lines, i))
            name = enclosing["name"] if enclosing else None
            if name is None:
                problems.append(f"{where(i)}: failure record outside any function")
            elif name not in FAILURE_HELPERS:
                problems.append(
                    f"{where(i)}: `{name}` writes a failure record but is not a failure helper; "
                    f"route the site through one of {sorted(FAILURE_HELPERS)} or add the helper here with its family"
                )

        if SPAWN_LOG in line:
            spawn_logs += 1
            enclosing = innermost_function(record, source_offset(lines, i))
            name = enclosing["name"] if enclosing else None
            if name is None:
                problems.append(f"{where(i)}: spawn refusal record outside any function")
            elif name not in SPAWN_REFUSAL_HELPERS:
                problems.append(
                    f"{where(i)}: `{name}` writes a spawn refusal record but is not a registered helper"
                )

        if FIRST_CAUSE in line and not line.lstrip().startswith("//"):
            first_causes += 1
            enclosing = innermost_function(record, source_offset(lines, i))
            if enclosing is None:
                problems.append(f"{where(i)}: first cause recorded outside any function")
            else:
                origin = source_set.origin(enclosing["span"]["start"])[0].name
                owner = (origin, enclosing["name"])
                if owner not in FIRST_CAUSE_FNS:
                    allowed = ", ".join(f"{file}:{name}" for file, name in sorted(FIRST_CAUSE_FNS))
                    problems.append(
                        f"{where(i)}: first cause recorded outside {allowed}; "
                        "return the Failure from the nested step and record it at the body boundary or expansion loop"
                    )
                else:
                    first_cause_fns.add(owner)

    bodies = declared_bodies(record, source, set(FAILURE_HELPERS) | set(SPAWN_REFUSAL_HELPERS))
    for name, family in FAILURE_HELPERS.items():
        if name not in bodies:
            problems.append(f"{path.name}: failure helper `{name}` is gone; update this gate")
            continue
        body = bodies[name]
        if FAILURE_LOG not in body:
            problems.append(f"{path.name}: `{name}` does not write a failure record")
        if "return .{ .shape" not in body and "return .{ .internal" not in body:
            problems.append(f"{path.name}: `{name}` logs a failure record but does not return a classified Failure")

    for name in SPAWN_REFUSAL_HELPERS:
        if name not in bodies:
            problems.append(f"{path.name}: spawn refusal helper `{name}` is gone; update this gate")
            continue
        body = bodies[name]
        if SPAWN_LOG not in body:
            problems.append(f"{path.name}: `{name}` does not write the spawn refusal record")
        if ".failure = .{ .shape = .{ .spawn" not in body and ".failure = .{ .internal = .{ .decode = .{ .spawn" not in body:
            problems.append(f"{path.name}: `{name}` does not return a spawn Failure")

    for i, line in enumerate(lines):
        if "decline.record(" in line or "decline step=" in line:
            problems.append(
                f"{where(i)}: retired failure channel; return `Failure` or use the local first-cause form"
            )

    if first_causes != EXPECTED_FIRST_CAUSES:
        problems.append(
            f"{path.name}: expected {EXPECTED_FIRST_CAUSES} first-cause records, found {first_causes}; "
            "update this gate with the new body boundary or expansion loop"
        )
    missing_first_cause_fns = FIRST_CAUSE_FNS - first_cause_fns
    if missing_first_cause_fns:
        missing = sorted(f"{file}:{name}" for file, name in missing_first_cause_fns)
        problems.append(
            f"{path.name}: first cause missing from {missing}; "
            "each body boundary and expansion loop must keep its local first cause"
        )

    if problems:
        for problem in problems:
            print(problem)
        print(
            f"failure origins: FAIL  {len(problems)} problem(s), "
            f"{failure_logs} failure record(s), {spawn_logs} spawn refusal record(s)"
        )
        return 1
    print(
        f"failure origins: OK  {failure_logs} failure record(s) in {len(FAILURE_HELPERS)} helpers, "
        f"{spawn_logs} spawn refusal record(s), {first_causes} first-cause record(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
