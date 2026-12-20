#!/usr/bin/env python3
"""Keep the body-container enumerations and the InstLoc locators in step.

`InstView.childBodies` says which instructions carry a body, `emitBody` says which ones it lays a body
down for, `EmissionOrder.recordBody` says which ones the emission order descends into, and
`TagSets.body_host` is the list of body-hosting tags (the containers plus the join-less `z_call`
cleanup host). They are the same set seen from four ends, and the failures are not symmetric. Adding
a host to `emitBody` alone makes the order check skip a body the emitter lays down. Adding one to
`recordBody` alone gives the graph emission nodes and positions for a body the emitter never emits.
Adding one to `childBodies` alone makes the emitter treat a host as a leaf, which drops the body's
instructions and fails the emitted-body walk loudly. Adding one to `TagSets.body_host` alone is the
quietest: the fallback arm is what refuses a container the switch above did not name, so a host
missing from the list gets passed through to the backend as if it were a leaf instruction.

So the rule is one set in four places: `TagSets.body_host`, `childBodies`' arms plus the two switch
tags its callers expand specially, the tags whose `emitBody` arm expands a body, and the tags whose
`recordBody` arm recurses into a child. An `emitBody` arm counts as body-expanding when it calls
`emitChild`, `emitBody` or `emitSwitch`, or hands the work to a helper that does. A `recordBody` arm
counts when it calls `recordBody` itself. Both rules separate a body host from `repeat`, whose arm
names a loop body but appends a branch, and from `z_yield`, which records a suspend point without
owning a body. `z_call` is a host and a suspend point: its arm records the point and then descends
into the cleanup child.

Every one of those four is read from the source index: the arms are the switch cases the parser
saw, not lines beginning with a dot, and `TagSets.body_container` is the array literal inside the member
declaration the index publishes. Counting braces per line cannot answer either question -- the
pass has 157 lines whose string literals contain `{` or `}`, and a tag list is a multi-line literal
whose elements a line scan cannot separate from the dotted paths around it.

The two InstLoc walkers are a fifth consumer, not a fifth source of the set. They descend
`Air.Inst.Tag` through if/else chains, so the compiler cannot catch a new host there the way it
catches a missing arm in an exhaustive switch. They must reach
`TagSets.body_host - {try, try_cold, try_ptr, try_ptr_cold}`: try bodies are not located
instruction bodies (`writeBodyAt`/`bodyContaining` refuse `.try_body`), and a cleanup body is hosted
by the `z_call` site through `singleBodyWindow` like any other single-body host. The walkers'
conditions and the `singleBodyWindow` switch are read through expression facts, not line scans.

The walks that ask `TagSets.isSwitchTag` instead of naming both tags are held to the same standard.
The gate requires a branch whose *condition* is the predicate call -- the condition span comes from
the index's conditional fact -- and whose body expands the arms (the switch payload decode, or a
call to a helper that decodes it). A mention in a comment, a call whose result is discarded, or a
comment standing in for the call while only one tag is handled are all refused, which a text search
for the call name would have accepted.

Usage:
    python3 work/gates/check-body-container-lockstep.py [--file src/z_lowering.zig]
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
from zig_source_ast_client import SourceAstError  # noqa: E402

HOST_LIST = "body_host"
CONTAINER_LIST = "body_container"
SWITCH_TAGS = {"switch_br", "loop_switch_br"}
SWITCH_HELPER = "isSwitchTag"
EXPANDS = ("emitChild(", "emitBody(", "emitSwitch(")
# The walks that expand a switch's arms one at a time. Each must special-case both switch tags,
# because a switch holds one body per case and `childBodies`' two slots cannot.
SWITCH_WALKS = ("checkLoweredAir", "checkEmitOrder")
# The order-recording walk whose switch arms are read alongside `childBodies` and `emitBody`.
RECORD_WALK = "recordBody"
# The two InstLoc walks that locate bodies before the plan exists. They descend Air.Inst.Tag with
# if/else chains rather than a switch, so the compiler cannot catch a new container for them.
INST_LOC_WALKS = ("locateNextExpansionRec", "locateInstRec")
INST_LOC_HELPER = "singleBodyWindow"
# Try bodies are not located instruction bodies; writeBodyAt/bodyContaining refuse .try_body. The
# cleanup body has no tag of its own: its host is the z_call site, which is not a body container.
INST_LOC_EXCLUDED = {"try", "try_cold", "try_ptr", "try_ptr_cold"}
# The switch-payload decode every walk performs inside the branch the predicate decides. Requiring
# it is what separates "the predicate decides this branch" from "the predicate is mentioned here".
SWITCH_ARM_DECODE = "pl_op_switch"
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


def switch_helper_tags(record, source):
    """Return the tags `TagSets.isSwitchTag` names in its true arms.

    The walks ask the helper instead of spelling both tags out, so the gate reads the helper's
    switch once and then treats a walk that branches on it as covering the whole set. The `else`
    arm is the deliberate residual ("every other tag is not a switch") and is not a tag name.
    """
    tags: set[str] = set()
    for labels, _body in arms_for(record, source, SWITCH_HELPER, "tag"):
        tags |= {label for label in labels if label != "else"}
    return tags


def decodes_switch_arms(record, source, expressions, branch):
    """Whether a branch body expands a switch's arms, directly or through one helper.

    `checkLoweredAir` hands the expansion to `enqueueSwitchArms`, while `checkEmitOrder` and the two
    InstLoc walks decode the payload in place. Both mean the same thing here -- the branch the
    predicate decided is where the arms are walked -- so the test accepts the decode in the branch
    or one hop away, the same depth `expands` uses for the emitter's arms.
    """
    if SWITCH_ARM_DECODE in source.slice(branch):
        return True
    for call in expressions.of_kind(branch, "call"):
        name = expressions.text(call["name"])
        matches = [function for function in record["functions"] if function["name"] == name]
        if len(matches) != 1:
            continue
        if SWITCH_ARM_DECODE in source.slice(matches[0]["body_span"]):
            return True
    return False


def predicate_branch(record, source, function_name, helper):
    """Whether `function_name` has a branch whose condition is `TagSets.<helper>(...)`.

    The walks ask the predicate instead of naming both tags, so the gate has to know the call
    *decides a branch*, not merely appears: a mention in a comment, a call whose result is
    discarded, or a guard wrapped around an unrelated statement would all pass a text search while
    leaving the arms unexpanded. The condition comes from the index's conditional fact, so the
    answer is structural, and the branch body must expand the switch's arms -- which is what
    asking the predicate is for.
    """
    function = one_function(record, source, function_name)
    expressions = Expressions(record, source)
    call = "TagSets." + helper + "("
    for conditional in record["conditionals"]:
        if conditional["function"] != function["id"]:
            continue
        condition = "".join(expressions.text(conditional["condition_span"]).split())
        negated = condition.startswith("!")
        predicate = condition[1:] if negated else condition
        if not (predicate.startswith(call) and predicate.endswith(")")):
            continue
        branch = conditional["else_span"] if negated else conditional["body_span"]
        if branch["start"] == branch["end"]:
            continue
        if decodes_switch_arms(record, source, expressions, branch):
            return True
    return False


def tag_list(record, source, name):
    """Return the tags of the root `name` array literal.

    The declaration is a fact, and the literal inside it is an `array_literal` fact whose parts are
    the element spans. A declaration the index does not publish is a shape change, not an empty
    list.
    """
    matches = [decl for decl in record["root_declarations"] if decl["name"] == name and not decl["is_import"]]
    if len(matches) != 1:
        sys.exit(f"{name}: expected one root declaration, found {len(matches)}")
    expressions = Expressions(record, source)
    literals = [
        fact
        for fact in expressions.of_kind(matches[0]["span"], "array_literal")
        if expressions.text(fact["base"]) == "Air.Inst.Tag"
    ]
    if len(literals) != 1:
        sys.exit(f"{name}: expected one `[_]Air.Inst.Tag{{...}}` literal, found {len(literals)}")
    return {normalized(part) for part in expressions.parts(literals[0])}


def inst_loc_container_tags(record, source, switch_tags):
    """Return the body-hosting tags each InstLoc walk reaches.

    Each walk descends an if/else chain on `inst_tag`; a condition that compares it to a tag is an
    expression fact `(inst_tag == .tag)`, and a call to `TagSets.isSwitchTag` reaches the two
    switch tags by the same predicate the other walks use. `singleBodyWindow` supplies the
    block/loop/inline arms both walks delegate to. Both functions must call that helper: adding an
    arm to the helper but dropping the call would leave the reach in the helper, not in the walker.
    """
    expressions = Expressions(record, source)
    window_tags: set[str] = set()
    for tags, _body in arms_for(record, source, INST_LOC_HELPER, "inst_tag"):
        window_tags |= tags
    reached: dict[str, set[str]] = {}
    for name in INST_LOC_WALKS:
        function = one_function(record, source, name)
        if not expressions.calls_named(function["body_span"], INST_LOC_HELPER):
            sys.exit(f"{name}: does not call {INST_LOC_HELPER}")
        tags: set[str] = set(window_tags)
        if predicate_branch(record, source, name, SWITCH_HELPER):
            tags |= switch_tags
        for call in expressions.of_kind(function["body_span"], "call"):
            if "inst_tag==." not in expressions.text(call["span"]):
                continue
            for fact in expressions.within(call["span"]):
                if fact["kind"] != "member":
                    continue
                if expressions.text(fact["base"]) != "":
                    continue
                tags.add(expressions.text(fact["name"]))
        reached[name] = tags
    return reached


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


def records_body(body: str) -> bool:
    """Whether one `recordBody` arm recurses into a child body.

    The switch is exhaustive, so the arms that lay down a suspend point or a leaf value name no
    child. A container that reaches the fallback is refused by `TagSets.isBodyContainer`, so it cannot
    look body-expanding here either.
    """
    return "self.recordBody(" in body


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

    listed = tag_list(record, source, HOST_LIST)
    containers = tag_list(record, source, CONTAINER_LIST)
    if not containers <= listed:
        print("TagSets.body_host is missing containers: %s" % ", ".join(sorted(containers - listed)))
        return 1
    extra_hosts = listed - containers
    if extra_hosts != {"z_call"}:
        print("TagSets.body_host adds more than the z_call cleanup host: %s" % ", ".join(sorted(extra_hosts)))
        return 1
    helper_tags = switch_helper_tags(record, source)
    if helper_tags != SWITCH_TAGS:
        print(f"TagSets.{SWITCH_HELPER} names {', '.join(sorted(helper_tags))}, want {', '.join(sorted(SWITCH_TAGS))}")
        return 1
    checks: set[str] = set()
    for tags, _body in arms_for(record, source, "childBodies", "inst_tag"):
        checks |= tags
    # The callers expand a switch's arms one by one, because a switch holds one body per case and
    # `childBodies`' two slots cannot. Both walks have to do it, either by naming both tags or by
    # asking the helper the gate just checked; one of them skipping the arms is the failure.
    special = set()
    for name in SWITCH_WALKS:
        if predicate_branch(record, source, name, SWITCH_HELPER):
            special |= helper_tags
            continue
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

    recorded: set[str] = set()
    for tags, body in arms_for(record, source, RECORD_WALK, "AirView.tagOf(self.sema, inst)"):
        if records_body(body):
            recorded |= tags

    only_checks = sorted(checks - emits)
    only_emits = sorted(emits - checks)
    if only_checks or only_emits:
        if only_checks:
            print("childBodies checks bodies emitBody never expands: %s" % ", ".join(only_checks))
        if only_emits:
            print("emitBody expands bodies childBodies never walks into: %s" % ", ".join(only_emits))
        return 1
    only_unrecorded = sorted(checks - recorded)
    only_recorded = sorted(recorded - checks)
    if only_unrecorded or only_recorded:
        if only_unrecorded:
            print("recordBody does not descend into: %s" % ", ".join(only_unrecorded))
        if only_recorded:
            print("recordBody descends into tags childBodies never walks into: %s" % ", ".join(only_recorded))
        return 1
    absent = sorted(checks - listed)
    extra = sorted(listed - checks)
    if absent or extra:
        if absent:
            print("TagSets.body_host is missing hosts the walk knows: %s" % ", ".join(absent))
        if extra:
            print("TagSets.body_host names tags that carry no body: %s" % ", ".join(extra))
        return 1

    expected = listed - INST_LOC_EXCLUDED
    for name, reached in inst_loc_container_tags(record, source, helper_tags).items():
        missing = sorted(expected - reached)
        extra = sorted(reached - expected)
        if missing or extra:
            if missing:
                print("%s does not reach: %s" % (name, ", ".join(missing)))
            if extra:
                print("%s reaches beyond the body set: %s" % (name, ", ".join(extra)))
            return 1
    print("body hosts agree in all four places: %s" % " ".join(sorted(checks)))
    print("InstLoc locators reach: %s" % " ".join(sorted(expected)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
