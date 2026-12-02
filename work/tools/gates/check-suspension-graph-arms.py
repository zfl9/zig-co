#!/usr/bin/env python3
"""Require every control-flow tag to be classified by the suspension graph's edge rules.

`SuspensionGraph.build` is the single place an edge rule is written: the body tree says where a
container's child starts, `repeat` says where the back edge goes, `switch_dispatch` where the head
is, and a suspend point where its continuation is. Every other tag falls through to the next node.
That default is right for an arithmetic instruction and wrong for anything control flow -- a
container that falls through drops its whole body from the graph, a suspend point that falls through
loses the cut the criterion is about, and a terminator that falls through keeps a dead instruction
reachable. None of the three fails to compile: the value is placed on the stack, or the read is
classified as crossing a suspension it does not cross, and the resume reads storage that suspension
destroyed. A missing edge is quiet in the same way, which is why the constructor's own comment points
here instead of asking a reviewer to remember.

The control-flow sets are derived from upstream, never written here. `Air/Liveness.zig`'s
`analyzeInst` has to answer every tag, and its arms already state the three answers this gate needs:

  * `analyzeInstBlock`, `analyzeInstLoop`, `analyzeInstCondBr`, `analyzeInstSwitchBr` -- the tag owns
    a child body and a join position, so it is a container;
  * `analyzeInstBr`, `analyzeInstRepeat`, `analyzeInstSwitchDispatch` -- the tag names a non-child
    target (a join, a loop head, a switch head);
  * `analyzeFuncEnd` -- control does not continue in this function.

A helper this gate does not know is red instead of ignored: a new control-flow family has to be
classified into one of the three here before upstream can use it, which is the moment the question
"which edge rule does it need" gets asked. The per-arm value helpers (`analyzeOperands`) say the arm
carries no control flow, and an arm whose body is exactly `unreachable` must name a tag the pass
never hands to Liveness -- the fork's own `z_*` tags and the two `inferred_alloc` placeholders.

Three equivalences then close the loop:

  * the derived container set must equal `TagSets.body_container_tags`, the table the emitter also walks, so a
    tag added to one side only fails;
  * the graph's outer `switch (tag)` must carry exactly
    `(container - lowered try) + branch + terminator + {z_yield, z_call}` arms;
  * every `Air.Inst.Tag` must appear in exactly one `analyzeInst` arm, and `TagSets.count` must equal
    the number of tags upstream declares, so a stale count or a half-read table cannot go green.

The four lowered-try containers are excluded from the graph's arm set on purpose: a lowered try is
laid down as a flag/payload stand-in pair, and the constructor gives the pair its edges from
`lowered_try_of` before the tag switch. The exclusion is checked the other way (each must still be a
`TagSets.body_container_tags` member and a Liveness container), so a tag dropped from the table without being
dropped here fails.

Usage:
    python3 work/tools/gates/check-suspension-graph-arms.py [--file src/z_lowering.zig]
                                                           [--liveness src/Air/Liveness.zig]
                                                           [--air src/Air.zig]
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from air_facts import air_tag_docs  # noqa: E402 (sibling helper, located by its own marker)
from expression_facts import Expressions  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    SourceText,
    load_file,
)

CONTAINER_LIST = "body_container_tags"
# The pass's suspend-point table; the graph's arm switch must name exactly these tags.
SUSPEND_LIST = "suspend_point"

# The function whose switches spell the edge rules, the upstream function they are derived from, and
# the subject both tag switches read.
FUNCTION = "build"
LIVENESS_FUNCTION = "analyzeInst"
CONDITION = "tag"

# Upstream's own division of the control-flow tags. A helper reached from an `analyzeInst` arm but
# absent here is red: the gate refuses to guess which edge a new family needs.
EDGE_HELPERS = {
    "analyzeInstBlock": "body_container",
    "analyzeInstLoop": "body_container",
    "analyzeInstCondBr": "body_container",
    "analyzeInstSwitchBr": "body_container",
    "analyzeInstBr": "branch",
    "analyzeInstRepeat": "branch",
    "analyzeInstSwitchDispatch": "branch",
    "analyzeFuncEnd": "terminator",
}

# Upstream arms that read operands and lay no control flow down. Naming them keeps the "every arm
# carries an answer" rule from having to treat a large value arm as an error.
VALUE_HELPERS = frozenset({"analyzeOperands"})

# Tags that reach Liveness as `unreachable`: the pass expands or lays them down itself, and the two
# inferred-alloc placeholders never survive to the backend. Membership is by prefix, so a new fork tag
# does not need this file edited to be admitted -- it needs the *pass* to keep it away from Liveness.
UNREACHABLE_PREFIXES = ("inferred_alloc", "z_")

# The two suspend points the fork makes the graph cut at. Upstream has no suspend tag, so this is the
# one part of the expected set the source derives: `TagSets.suspend_point` is the pass's own table,
# read through `tag_list` below. It is read rather than restated here, because a literal here is a
# fourth copy of the set and the graph's arm switch is one of the three that has to agree with it.

# Containers the constructor handles before the tag switch, through the two `lowered_try_of` maps.
LOWERED_TRY = frozenset({"try", "try_cold", "try_ptr", "try_ptr_cold"})


def normalized(tag: str) -> str:
    """Return a tag's semantic name: no leading dot, no quotes a keyword needs."""
    tag = tag.strip()
    if tag.startswith("."):
        tag = tag[1:]
    if tag.startswith('@"') and tag.endswith('"'):
        return tag[2:-1]
    return tag


def one_function(record, name, source_set=None, origin_name=None):
    """Return the record of the one function with this name, or fail naming the count.

    A merged pass record can hold several functions with the same local name (`build` exists on
    `PlanSession`, `PlanTables` and `SuspensionGraph`); the origin file is what distinguishes the
    one the gate audits.
    """
    functions = [function for function in record["functions"] if function["name"] == name]
    if origin_name is not None:
        functions = [
            function
            for function in functions
            if source_set.origin(function["span"]["start"])[0].name == origin_name
        ]
    if len(functions) != 1:
        raise SourceAstError(f"{name}: expected one declaration, found {len(functions)}")
    return functions[0]


def tag_switches(record, source, function_name, require_condition, source_set=None, origin_name=None):
    """Return the function's outermost switches on `tag`, in source order.

    A nested switch on the same identifier answers a different question (a body kind, a tracked
    state); `parent` is what separates the dispatch from the arm's own switches. `analyzeInst`
    dispatches on `inst_tags[@intFromEnum(inst)]`, not on a bare `tag`, so its caller asks for the
    outermost switch and requires it to be the only one.
    """
    function = one_function(record, function_name, source_set, origin_name)
    switches = [
        switch
        for switch in record["switches"]
        if switch["function"] == function["id"] and switch["parent"] is None
    ]
    if require_condition:
        switches = [
            switch
            for switch in switches
            if source.collapsed(switch["condition_span"]) == CONDITION
        ]
    if not switches:
        raise SourceAstError(f"{function_name} has no top-level switch on `{CONDITION}`")
    return switches


def tag_list(record, source, name):
    """Return the tags of the root `name` array literal, read from the index."""
    matches = [decl for decl in record["root_declarations"] if decl["name"] == name and not decl["is_import"]]
    if len(matches) != 1:
        raise SourceAstError(f"{name}: expected one root declaration, found {len(matches)}")
    expressions = Expressions(record, source)
    literals = [
        fact
        for fact in expressions.of_kind(matches[0]["span"], "array_literal")
        if expressions.text(fact["base"]) == "Air.Inst.Tag"
    ]
    if len(literals) != 1:
        raise SourceAstError(f"{name}: expected one `[_]Air.Inst.Tag{{...}}` literal, found {len(literals)}")
    return {normalized(part) for part in expressions.parts(literals[0])}

def tag_count(record, source):
    """Return the root `count` literal, the row count the pass asserts against upstream."""
    matches = [decl for decl in record["root_declarations"] if decl["name"] == "count" and not decl["is_import"]]
    if len(matches) != 1:
        raise SourceAstError(f"count: expected one root declaration, found {len(matches)}")
    text = source.collapsed(matches[0]["span"])
    found = re.search(r"=([0-9]+);?$", text)
    if found is None:
        raise SourceAstError(f"count is not an integer literal: {text!r}")
    return int(found.group(1))

def liveness_edges(record, source, all_tags):
    """Derive the control-flow families from `analyzeInst`'s arms.

    Returns the three sets plus the tags the function answers with, so the caller can prove that
    upstream classifies every tag exactly once.
    """
    expressions = Expressions(record, source)
    groups = {"body_container": set(), "branch": set(), "terminator": set()}
    answered = set()
    for switch in tag_switches(record, source, LIVENESS_FUNCTION, require_condition=False):
        for case in switch["cases"]:
            tags = {normalized(label) for label in case["labels"]}
            if not tags:
                raise SourceAstError("an `analyzeInst` arm names no tag: the index lost a case label")
            unknown_tags = tags - all_tags
            if unknown_tags:
                raise SourceAstError(
                    "`analyzeInst` names tags upstream does not declare: %s"
                    % ", ".join(sorted(unknown_tags))
                )
            calls = {expressions.text(fact["name"]) for fact in expressions.of_kind(case["target_span"], "call")}
            helpers = {name for name in calls if name.startswith(("analyzeInst", "analyzeFunc"))}
            unknown = sorted(helpers - set(EDGE_HELPERS) - VALUE_HELPERS)
            if unknown:
                raise SourceAstError(
                    "`analyzeInst` reaches helper(s) this gate cannot classify: %s"
                    "\n  teach EDGE_HELPERS which edge family each one names, or VALUE_HELPERS that"
                    "\n  it carries no control flow" % ", ".join(unknown)
                )
            kinds = {EDGE_HELPERS[name] for name in helpers if name in EDGE_HELPERS}
            if len(kinds) > 1:
                raise SourceAstError(
                    "one `analyzeInst` arm reaches two edge families (%s): %s"
                    % (", ".join(sorted(kinds)), ", ".join(sorted(tags)))
                )
            if not kinds:
                body = source.collapsed(case["target_span"])
                if body == "unreachable":
                    unanchored = sorted(
                        tag for tag in tags if not tag.startswith(UNREACHABLE_PREFIXES)
                    )
                    if unanchored:
                        raise SourceAstError(
                            "`analyzeInst` calls these tags unreachable although the pass hands them"
                            " over: %s" % ", ".join(unanchored)
                        )
                    answered |= tags
                    continue
                if not calls & VALUE_HELPERS:
                    raise SourceAstError(
                        "an `analyzeInst` arm neither reads operands nor names an edge family: %s"
                        % ", ".join(sorted(tags))
                    )
            duplicates = answered & tags
            if duplicates:
                raise SourceAstError(
                    "an `analyzeInst` tag is answered twice: %s" % ", ".join(sorted(duplicates))
                )
            answered |= tags
            for kind in kinds:
                groups[kind] |= tags
    return groups["body_container"], groups["branch"], groups["terminator"], answered


def graph_arms(record, source, source_set):
    """Return the tags named by the constructor's outer `switch (tag)` arms.

    Only the outermost switch contributes: the function also switches on a body's tag, and those
    labels answer a different question. `else` is a case label in the index and no tag anywhere.
    """
    return {
        normalized(label)
        for switch in tag_switches(
            record, source, FUNCTION, require_condition=True, source_set=source_set,
            origin_name="SuspensionGraph.zig",
        )
        for case in switch["cases"]
        for label in case["labels"]
        if normalized(label) != "else"
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    parser.add_argument("--liveness", type=pathlib.Path, default=REPO_ROOT / "src/Air/Liveness.zig")
    parser.add_argument("--air", type=pathlib.Path, default=REPO_ROOT / "src/Air.zig")
    args = parser.parse_args()

    try:
        source_set = lowering_sources.load(args.file)
        record = source_set.record
        source = source_set.source
        all_tags = set(air_tag_docs(load_file(args.air)))
        count = tag_count(record, source)
        containers = tag_list(record, source, CONTAINER_LIST)
        suspends = tag_list(record, source, SUSPEND_LIST)
        answered = graph_arms(record, source, source_set)
        liveness = load_file(args.liveness)
        declared, branch, terminator, liveness_answered = liveness_edges(
            liveness, SourceText(args.liveness, liveness), all_tags
        )
    except SourceAstError as error:
        print(f"FAIL: {error}")
        return 1

    if count != len(all_tags):
        print(f"TagSets.count is {count}, upstream declares {len(all_tags)} tags")
        print("the pass asserts this same number at comptime; one of the two sides is stale")
        return 1
    if liveness_answered != all_tags:
        missing = sorted(all_tags - liveness_answered)
        print("tags `analyzeInst` never answers: %s" % ", ".join(missing))
        return 1
    if containers != declared:
        only_table = sorted(containers - declared)
        only_liveness = sorted(declared - containers)
        print("TagSets.body_container_tags and upstream's container arms disagree: %d vs %d" % (len(containers), len(declared)))
        if only_table:
            print("  only in TagSets.body_container_tags: %s" % ", ".join(only_table))
        if only_liveness:
            print("  only in upstream's container arms: %s" % ", ".join(only_liveness))
        print("a container the graph does not know drops its whole body from the graph")
        return 1
    if not answered:
        print("no arm labels parsed out of the constructor: the check cannot answer")
        return 1
    if LOWERED_TRY - declared:
        print("a lowered-try container left the container set: %s" % ", ".join(sorted(LOWERED_TRY - declared)))
        print("the exclusion here assumes the tag is still a container on both sides")
        return 1

    groups = {
        "body_container": declared - LOWERED_TRY,
        "suspend": suspends,
        "terminator": terminator,
        "branch": branch,
    }
    expected = set()
    for kind, tags in groups.items():
        overlap = expected & tags
        if overlap:
            print("%s: classified as more than one edge family" % ", ".join(sorted(overlap)))
            print("a tag with two edge rules has one of them silently dropped by the switch")
            return 1
        expected |= tags

    missing = sorted(expected - answered)
    if missing:
        print("control-flow tags with no edge arm: %s" % ", ".join(missing))
        for tag in missing:
            family = next(kind for kind, tags in groups.items() if tag in tags)
            print(f"  {tag}: {family}")
        print("the fallthrough arm would give this tag the next instruction as its only successor")
        return 1

    extra = sorted(answered - expected)
    if extra:
        print("edge arms for tags no derived set classifies: %s" % ", ".join(extra))
        print("an arm means the tag is a container, suspends, terminates, or branches -- say which")
        print("by teaching upstream's arm or this gate's EDGE_HELPERS, or drop the arm")
        return 1

    print(
        "suspension graph arms accounted for: %d = %d container + %d suspend + %d terminator + %d branch"
        % (
            len(answered),
            len(groups["body_container"]),
            len(groups["suspend"]),
            len(groups["terminator"]),
            len(groups["branch"]),
        )
    )
    print(
        "derived from analyzeInst: %d tags, %d container, %d branch, %d terminator"
        % (len(liveness_answered), len(declared), len(branch), len(terminator))
    )
    print("excluded before the switch (lowered try): %s" % " ".join(sorted(LOWERED_TRY)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
