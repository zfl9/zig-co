#!/usr/bin/env python3
"""Keep the three enumerations of AIR body containers in step.

`childrenOf` says which instructions carry a body, `emitBody` says which ones it lays a body
down for, and `TagSets.container` is the list the emitter's fallback arm reads to refuse a container it
did not lay down. They are the same set seen from three ends, and the three failures are not
symmetric. Adding a container to `emitBody` alone makes the order check skip a body the emitter lays
down -- the check gets weaker and nothing says so. Adding one to `childrenOf` alone makes the
emitter treat a container as a leaf, which drops the body's instructions and fails the emitted-body
walk loudly. Adding one to `TagSets.container` alone is the quietest of the three: the fallback arm is
what refuses a container the switch above did not name, so a container missing from the list gets
passed through to the backend as if it were a leaf instruction, and nothing in the pass notices.

So the rule is one set in three places: `TagSets.container`, `childrenOf`'s arms plus the two
switch tags its callers expand specially, and the tags whose `emitBody` arm expands a body. An arm
counts as body-expanding when its body calls `emitChild`, `emitBody` or `emitSwitch`, or hands the
work to a helper that does; that is what separates a container from `repeat`, whose arm names a loop
body but appends a branch.

Every one of those three is read from the source index: the arms are the switch cases the parser
saw, not lines beginning with a dot, and `TagSets.container` is the array literal inside the member
declaration the index publishes. Counting braces per line cannot answer either question -- the
pass has 157 lines whose string literals contain `{` or `}`, and a tag list is a multi-line literal
whose elements a line scan cannot separate from the dotted paths around it.

Usage:
    python3 work/tools/gates/check-body-container-lockstep.py [--file src/z_lowering.zig]
"""
import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from expression_facts import Expressions  # noqa: E402
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    members_for_container,
    find_container,
)

TAG_SETS = "TagSets"
CONTAINER_LIST = "container"
SWITCH_TAGS = {"switch_br", "loop_switch_br"}
EXPANDS = ("emitChild(", "emitBody(", "emitSwitch(")
# The walks that expand a switch's arms one at a time. Each must special-case both switch tags,
# because a switch holds one body per case and `childrenOf`'s two slots cannot.
SWITCH_WALKS = ("checkLoweredAir", "checkEmitOrder")
# A method call on the emitter: the one hop an arm's meaning can depend on.
HELPER_CALL = re.compile(r"self\.(\w+)\(")


def normalized(tag: str) -> str:
    """Return a tag's semantic name, without the leading dot or the quotes a keyword needs."""
    tag = tag.strip()
    if tag.startswith("."):
        tag = tag[1:]
    if tag.startswith('@"') and tag.endswith('"'):
        return tag[2:-1]
    return tag


def one_function(record, source, name):
    """Return the one function of this name, refusing an ambiguous or missing declaration."""
    matches = [function for function in record["functions"] if function["name"] == name]
    if len(matches) != 1:
        sys.exit(f"{name}: expected one declaration, found {len(matches)}")
    return matches[0]


def arms_for(record, source, function_name, selector):
    """Return [(tags, body text)] for the arms of one function's switch.

    The switch is selected by its condition text, because a function may hold several and the arms
    of one answer a different question than the arms of another. Every arm's body comes from the
    index's `target_span`, so a block arm yields the whole block and a one-line arm yields the
    expression; neither is reconstructed from line boundaries.
    """
    function = one_function(record, source, function_name)
    expressions = Expressions(record, source)
    candidates = [
        switch for switch in record["switches"] if switch["function"] == function["id"]
    ]
    selected = [
        switch
        for switch in candidates
        if expressions.text(switch["condition_span"]) == "".join(selector.split())
    ]
    if len(selected) != 1:
        sys.exit(
            f"{function_name}: expected one switch on `{selector}`, found {len(selected)} "
            f"of {len(candidates)} candidate(s)"
        )
    switch = selected[0]
    return [
        (
            {normalized(label) for label in case["labels"]},
            source.slice(case["target_span"]),
        )
        for case in switch["cases"]
    ]


def tag_list(record, source, name):
    """Return the tags of `TagSets.<name>`'s array literal.

    The member declaration is a fact, and the literal inside it is an `array_literal` fact whose
    parts are the element spans. A declaration the index does not publish is a shape change, not an
    empty list.
    """
    container = find_container(record, TAG_SETS, kind="struct")
    matches = [member for member in members_for_container(record, container) if member["name"] == name]
    if len(matches) != 1:
        sys.exit(f"TagSets.{name}: expected one member declaration, found {len(matches)}")
    expressions = Expressions(record, source)
    literals = [
        fact
        for fact in expressions.of_kind(matches[0]["type_span"], "array_literal")
        if expressions.text(fact["base"]) == "Air.Inst.Tag"
    ]
    if len(literals) != 1:
        sys.exit(
            f"TagSets.{name}: expected one `[_]Air.Inst.Tag{{...}}` literal, found {len(literals)}"
        )
    return {normalized(part) for part in expressions.parts(literals[0])}


def expands(record, source, body):
    """Whether an arm lays a body down, directly or through the helper it delegates to.

    An arm that decides what to emit and then hands the emission to a method named for it is still
    the arm that expands that body. Reading only the arm's own text would call it non-expanding,
    which is the quieter half of the mistake this check guards: the emitter would lay the body down
    while the order check skipped it.

    One hop, not the whole call graph. The question is whether *this arm* expands a body, and an arm
    that delegates expands it exactly when the method it names does. Following the chain further
    would answer a different question -- `emitZCall` hands its work to `emitChildCall`, which lays
    down a child's entry through machinery every site shares, so the chain reaches `emitChild` from
    a tag that carries no body at all. At that depth the check would call every tag a container.
    """
    if any(marker in body for marker in EXPANDS):
        return True
    for name in HELPER_CALL.findall(body):
        matches = [function for function in record["functions"] if function["name"] == name]
        if len(matches) != 1:
            continue
        if any(marker in source.slice(matches[0]["body_span"]) for marker in EXPANDS):
            return True
    return False


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", default=str(REPO_ROOT / "src/z_lowering.zig"), type=Path)
    args = parser.parse_args()

    try:
        source_set = lowering_sources.load(args.file)
    except SourceAstError as error:
        print(f"FAIL: {error}")
        return 1
    record = source_set.record
    source = source_set.source

    listed = tag_list(record, source, CONTAINER_LIST)
    checks: set[str] = set()
    for tags, _body in arms_for(record, source, "childrenOf", "tags[inst_idx]"):
        checks |= tags
    # The callers expand a switch's arms one by one, because a switch holds one body per case and
    # `childrenOf`'s two slots cannot. Both walks have to do it, or one of them skips the arms.
    special = set()
    for name in SWITCH_WALKS:
        body = source.slice(one_function(record, source, name)["body_span"])
        missing = sorted(tag for tag in SWITCH_TAGS if f"== .{tag}" not in body)
        if missing:
            print(f"{name} does not expand {', '.join(missing)}")
            return 1
        special |= SWITCH_TAGS
    checks |= special

    emits: set[str] = set()
    for tags, body in arms_for(record, source, "emitBody", "inst_tag"):
        if expands(record, source, body):
            emits |= tags

    only_checks = sorted(checks - emits)
    only_emits = sorted(emits - checks)
    if only_checks or only_emits:
        if only_checks:
            print("childrenOf checks bodies emitBody never expands: %s" % ", ".join(only_checks))
        if only_emits:
            print("emitBody expands bodies childrenOf never walks into: %s" % ", ".join(only_emits))
        return 1
    absent = sorted(checks - listed)
    extra = sorted(listed - checks)
    if absent or extra:
        if absent:
            print("TagSets.container is missing containers the walk knows: %s" % ", ".join(absent))
        if extra:
            print("TagSets.container names tags that carry no body: %s" % ", ".join(extra))
        return 1
    print("body containers agree in all three places: %s" % " ".join(sorted(checks)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
