#!/usr/bin/env python3
"""Require every control-flow tag to be classified by the suspension graph's edge rules.

`buildSuspensionGraph` is the single place an edge rule is written: the body tree says where a
container's child starts, `repeat` says where the back edge goes, `switch_dispatch` where the head
is, and a suspend point where its continuation is. Every other tag falls through to the next node.
That default is right for an arithmetic instruction and wrong for anything control flow -- a
container that falls through drops its whole body from the graph, a suspend point that falls through
loses the cut the criterion is about, and a terminator that falls through keeps a dead instruction
reachable. None of the three fails to compile: the value is placed on the stack, or the read is
classified as crossing a suspension it does not cross, and the resume reads storage that suspension
destroyed. A missing edge is quiet in the same way, which is why the constructor's own comment points
here instead of asking a reviewer to remember.

So the gate counts the arms and refuses a set it was not written for. The expected tags come from the
compiler's own tables where they exist (`TagSets.container`) and from three lists written here, each
with its reason:

  * suspend tags -- the two the fork makes suspend, whose edge is the continuation;
  * terminators -- control does not continue in this function;
  * branch tags -- the three that name a non-child target (a join, a loop head, a switch head).

Teaching a new container, suspend point, terminator or branch tag to the graph means editing this
list too, which is the moment to decide which edge rule the new tag needs. An ordinary value
instruction needs nothing: it appears in no list, so it is not expected.

The four lowered-try containers are excluded from the expected set on purpose: a lowered try is laid
down as a flag/payload stand-in pair, and the constructor gives the pair its edges from
`lowered_try_of` before the tag switch. The exclusion is checked the other way (each must still be a
`TagSets.container` member), so a tag dropped from the table without being dropped here fails.

Usage:
    python3 work/tools/gates/check-suspension-graph-arms.py [--file src/z_lowering.zig]
"""

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from expression_facts import Expressions  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    SourceText,
    find_container,
    load_file,
    members_for_container,
)

TAG_SETS = "TagSets"
CONTAINER_LIST = "container"

# The function whose switches spell the edge rules, and the subject both of its tag switches read.
FUNCTION = "buildSuspensionGraph"
CONDITION = "tag"

SUSPEND_TAGS = {"z_yield", "z_call"}
TERMINATOR_TAGS = {"ret", "ret_safe", "ret_load", "trap", "unreach"}
BRANCH_TAGS = {"br", "repeat", "switch_dispatch"}

# Containers the constructor handles before the tag switch, through the two `lowered_try_of` maps.
LOWERED_TRY = {"try", "try_cold", "try_ptr", "try_ptr_cold"}


def normalized(tag: str) -> str:
    """Return a tag's semantic name: no leading dot, no quotes a keyword needs."""
    tag = tag.strip()
    if tag.startswith("."):
        tag = tag[1:]
    if tag.startswith('@"') and tag.endswith('"'):
        return tag[2:-1]
    return tag


def tag_list(record, source, name):
    """Return the tags of `TagSets.<name>`'s array literal, read from the index."""
    container = find_container(record, TAG_SETS, kind="struct")
    matches = [member for member in members_for_container(record, container) if member["name"] == name]
    if len(matches) != 1:
        raise SourceAstError(f"TagSets.{name}: expected one member declaration, found {len(matches)}")
    expressions = Expressions(record, source)
    literals = [
        fact
        for fact in expressions.of_kind(matches[0]["type_span"], "array_literal")
        if expressions.text(fact["base"]) == "Air.Inst.Tag"
    ]
    if len(literals) != 1:
        raise SourceAstError(
            f"TagSets.{name}: expected one `[_]Air.Inst.Tag{{...}}` literal, found {len(literals)}"
        )
    return {normalized(part) for part in expressions.parts(literals[0])}


def graph_arms(record, source):
    """Return the tags named by the constructors's `switch (tag)` arms.

    Only the switches that switch on the tag contribute: the function also branches on a container's
    body kind, and those labels are the same tags but answer a different question. `else` is a case
    label in the index and no tag anywhere.
    """
    functions = [function for function in record["functions"] if function["name"] == FUNCTION]
    if len(functions) != 1:
        raise SourceAstError(f"{FUNCTION}: expected one declaration, found {len(functions)}")
    switches = [
        switch
        for switch in record["switches"]
        if switch["function"] == functions[0]["id"]
        and source.collapsed(switch["condition_span"]) == CONDITION
    ]
    if not switches:
        raise SourceAstError(f"{FUNCTION} has no switch on `{CONDITION}`")
    return {
        normalized(label)
        for switch in switches
        for case in switch["cases"]
        for label in case["labels"]
        if normalized(label) != "else"
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    args = parser.parse_args()

    try:
        record = load_file(args.file)
        source = SourceText(args.file, record)
        containers = tag_list(record, source, CONTAINER_LIST)
        answered = graph_arms(record, source)
    except SourceAstError as error:
        print(f"FAIL: {error}")
        return 1
    if not answered:
        print("no arm labels parsed out of the constructor: the check cannot answer")
        return 1

    if LOWERED_TRY - containers:
        print("a lowered-try container left TagSets.container: %s" % ", ".join(sorted(LOWERED_TRY - containers)))
        print("the exclusion here assumes the table still names the tag")
        return 1

    groups = {
        "container": containers - LOWERED_TRY,
        "suspend": SUSPEND_TAGS,
        "terminator": TERMINATOR_TAGS,
        "branch": BRANCH_TAGS,
    }
    classification = {}
    for kind, tags in groups.items():
        for tag in tags:
            if tag in classification:
                print(f"{tag}: classified as both {classification[tag]} and {kind}")
                print("a tag with two edge rules has one of them silently dropped by the switch")
                return 1
            classification[tag] = kind

    expected = set(classification)
    missing = sorted(expected - answered)
    if missing:
        print("control-flow tags with no edge arm: %s" % ", ".join(missing))
        for tag in missing:
            print(f"  {tag}: {classification[tag]}")
        print("the fallthrough arm would give this tag the next instruction as its only successor")
        return 1

    extra = sorted(answered - expected)
    if extra:
        print("edge arms for tags no list classifies: %s" % ", ".join(extra))
        print("an arm means the tag is a container, suspends, terminates, or branches -- say which")
        print("in this check's lists, or drop the arm and let the tag fall through")
        return 1

    print(
        "suspension graph arms accounted for: %d = %d container + %d suspend + %d terminator + %d branch"
        % (
            len(answered),
            len(groups["container"]),
            len(groups["suspend"]),
            len(groups["terminator"]),
            len(groups["branch"]),
        )
    )
    print("excluded before the switch (lowered try): %s" % " ".join(sorted(LOWERED_TRY)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
