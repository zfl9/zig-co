#!/usr/bin/env python3
"""Keep a failure's origin log and its recorded cause in one helper.

`Failure` is what a diagnostic can say about a refusal, and `log.debug("failure: ...")` is
the breadcrumb a reader of the debug transcript follows. If a site writes one without the other,
the log names an origin the diagnostic never learns, and the user's face of that drift is an
emitted-body check with no named origin.

The rule this gate enforces is structural:

  * every `failure:` line is written by a known failure helper;
  * every such helper returns a classified `Failure` (shape or internal);
  * spawn refusal logs come from the spawn refusal helper, and that helper records a spawn
    failure through the sink (its `limit` argument is the class switch, so it returns the tag);
  * the pass has one first-failure ledger and one writer: `FailureSink.fail` fills `first` only
    while it is empty, which is what makes the earliest refusal win however many steps run after
    it. `FailureSink.absorb` is the one consumer, and it asserts the reason exists;
  * a refusal is never carried as a value: `.failure` returns and `FailureOr(T)` are retired, so a
    true absence stays `?T` and `errdefer` keeps working on every refusal path.

Nothing else catches a helper that logs and forgets to record, or a sink writer that overwrites an
earlier failure: both compile, and the drift only shows up when a program is refused.

Usage:
    python3 work/gates/check-failure-origins.py [--file src/z_lowering.zig]
"""

import argparse
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, container_path, innermost_container  # noqa: E402

# Helpers that write the origin log and return a `Failure`. A new entry is a failure-channel
# decision, so it lands here with its family rather than by accident. The family text is the one
# `docs/failure-handling.md` documents: a helper's return is what decides who is told to act.
FAILURE_HELPERS = {
    "decodeAir": "internal.decode.air, a read of the body did not hold",
    "decodeAirFmt": "internal.decode.air, log carries fields of this origin",
    "decodeCallee": "internal.decode.callee, the callee a zcall names could not be read",
    "operandWalk": "internal.check.operand_walk, with the tag the message names",
    "decodeDrive": "internal.decode.drive, the @resume/@cancel family",
    "emittedBody": "internal.check.emitted_body, an emitted-body verification failure",
}

# The spawn refusal is its own log spelling because one refusal carries the structured size the
# user-facing diagnostic translates and every other one is a failed read of Sema's parts. The
# `limit` argument is the class switch, so the helper records the failure through the sink and
# yields `error.ZLoweringFail`; there is no separate log-only helper.
SPAWN_REFUSAL_HELPERS = {
    "spawnRefusal": "spawn refusal: shape.spawn with the frame size or alignment, or internal.decode.spawn",
}

# A helper is identified by its declaration owner as well as its name: another struct may have a
# method called `emittedBody` (for example FlatBody's emitted-body accessor), and matching on the
# bare name would mistake that declaration or one of its calls for the Failure helper.
FAILURE_HELPER_OWNER = ("FailureChannel.zig", "Failure")
SPAWN_REFUSAL_HELPER_OWNER = ("TaskSpawn.zig", None)
SINK_OWNER = ("FailureChannel.zig", "FailureSink")

FAILURE_LOG = 'log.debug("failure:'
SPAWN_LOG = 'log.debug("spawn-refusal:'
# The single ledger and its single writer. `fail` records and yields the tag; the guard is what
# makes the record sticky, and dropping it would let a later step overwrite the reported failure.
SINK_WRITER = "self.first = failure"
SINK_WRITER_GUARD = "if (self.first == null)"
SINK_WRITER_OWNER = ("FailureChannel.zig", "fail")
# The single consumer. The boundary ends the tag here, and the assertion is the always-on check
# that a tag can never arrive without a reason -- `fail` starts every refusal, and the expansion
# loops and the body pipeline only re-raise a tag they caught, so a missing one means the tag
# travelled through a path that did not record it.
SINK_CONSUMER_OWNER = ("FailureChannel.zig", "absorb")
SINK_CONSUMER_ASSERT = "alwaysAssert(self.first != null"
SINK_CONSUMER_TRANSPORT = "error.OutOfMemory"
# Retired channels. A refusal returned as a value is what disabled `errdefer`, so it is not a style
# preference: nothing may reintroduce the union that carried it.
RETIRED_VALUE_RETURN = ".{ .failure ="
RETIRED_UNION = "FailureOr"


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


def function_identity(record, source, function):
    """Return (origin file, owner container path, name) for one function declaration."""
    origin = source.origin(function["span"]["start"])[0].name
    container = innermost_container(record, function["span"])
    owner = container_path(record, container) if container is not None else None
    return origin, owner, function["name"]


def resolve_helpers(record, source, expected):
    """Map each expected helper name to the one declaration under its owner, or omit it."""
    helpers = {}
    for name, owner in expected.items():
        matches = [
            function
            for function in record["functions"]
            if function_identity(record, source, function) == (owner[0], owner[1], name)
        ]
        if len(matches) == 1:
            helpers[name] = matches[0]
    return helpers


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
    sink_writers = 0
    sink_writer_fns = set()
    sink_consumer_fns = set()

    expected_helpers = {
        **{name: FAILURE_HELPER_OWNER for name in FAILURE_HELPERS},
        **{name: SPAWN_REFUSAL_HELPER_OWNER for name in SPAWN_REFUSAL_HELPERS},
        "fail": SINK_OWNER,
        "absorb": SINK_OWNER,
    }
    helpers = resolve_helpers(record, source, expected_helpers)
    failure_helper_ids = {
        helpers[name]["id"] for name in FAILURE_HELPERS if name in helpers
    }
    spawn_refusal_ids = {
        helpers[name]["id"] for name in SPAWN_REFUSAL_HELPERS if name in helpers
    }

    for i, line in enumerate(lines):
        if FAILURE_LOG in line:
            failure_logs += 1
            enclosing = innermost_function(record, source_offset(lines, i))
            name = enclosing["name"] if enclosing else None
            if name is None:
                problems.append(f"{where(i)}: failure record outside any function")
            elif enclosing["id"] not in failure_helper_ids:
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
            elif enclosing["id"] not in spawn_refusal_ids:
                problems.append(
                    f"{where(i)}: `{name}` writes a spawn refusal record but is not a registered helper"
                )

        if SINK_WRITER in line and not line.lstrip().startswith("//"):
            sink_writers += 1
            enclosing = innermost_function(record, source_offset(lines, i))
            if enclosing is None:
                problems.append(f"{where(i)}: first-failure record outside any function")
            else:
                origin = source_set.origin(enclosing["span"]["start"])[0].name
                owner = (origin, enclosing["name"])
                if owner != SINK_WRITER_OWNER:
                    problems.append(
                        f"{where(i)}: `{owner[0]}:{owner[1]}` writes the first-failure slot; "
                        f"only {SINK_WRITER_OWNER[0]}:{SINK_WRITER_OWNER[1]} may, so the record stays sticky"
                    )
                else:
                    sink_writer_fns.add(owner)

        for retired in (RETIRED_VALUE_RETURN, RETIRED_UNION):
            if retired in line and not line.lstrip().startswith("//"):
                problems.append(
                    f"{where(i)}: retired refusal channel `{retired}`; "
                    "return the tag through `sink.fail(failure)` and keep absence in `?T`"
                )

    bodies = {
        name: source.slice(function["body_span"]) for name, function in helpers.items()
    }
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
        if (
            "sink.fail(.{ .shape = .{ .spawn" not in body
            and "sink.fail(.{ .internal = .{ .decode = .{ .spawn" not in body
        ):
            problems.append(f"{path.name}: `{name}` does not record a spawn Failure")

    fail_body = bodies.get("fail")
    if fail_body is None:
        problems.append(f"{path.name}: `FailureSink.fail` is gone; update this gate")
    else:
        if SINK_WRITER not in fail_body:
            problems.append(f"{path.name}: `fail` does not record the failure")
        if SINK_WRITER_GUARD not in fail_body:
            problems.append(
                f"{path.name}: `fail` records without the `{SINK_WRITER_GUARD}` guard; "
                "a later refusal would overwrite the one the boundary reports"
            )
    absorb_body = bodies.get("absorb")
    if absorb_body is None:
        problems.append(f"{path.name}: `FailureSink.absorb` is gone; update this gate")
    else:
        if SINK_CONSUMER_ASSERT not in absorb_body:
            problems.append(
                f"{path.name}: `absorb` swallows `error.ZLoweringFail` without asserting a recorded failure"
            )
        if SINK_CONSUMER_TRANSPORT not in absorb_body:
            problems.append(f"{path.name}: `absorb` does not hand the transport errors back")

    for i, line in enumerate(lines):
        if "decline.record(" in line or "decline step=" in line:
            problems.append(
                f"{where(i)}: retired failure channel; return `Failure` or use the local first-cause form"
            )

    if sink_writers != 1:
        problems.append(
            f"{path.name}: expected exactly one first-failure writer, found {sink_writers}; "
            "the body boundary's sink is the pass's only ledger"
        )
    if sink_writer_fns != {SINK_WRITER_OWNER}:
        missing = sorted(f"{file}:{name}" for file, name in {SINK_WRITER_OWNER} - sink_writer_fns)
        problems.append(f"{path.name}: first-failure writer missing from {missing}")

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
        f"{spawn_logs} spawn refusal record(s), 1 first-failure writer"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
