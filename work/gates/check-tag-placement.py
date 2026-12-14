#!/usr/bin/env python3
"""Require every tag the emitter singles out to be accounted for.

Three questions, all about `emitBody` and the tag tables above it.

First, `TagSets.non_register` lists the tags the flat emitter does not keep in a register. Each of them
has a place in `emitBody`: an arm of its own, or a name in the fallback arm's refusal list. That is
not an accident of how the switch happens to be written -- it is the claim the set makes. A tag in
the set that has no arm falls through to the fallback, which carries an unrecognised instruction
verbatim to the backend. For a value instruction that is the correct answer; for one the pass has
already declared it will not keep, it means the pass believes someone else will handle it and nobody
was told. A fork z instruction (`z_spawn`, `z_task`) reaching the backend unexpanded is
exactly this shape of silence.

Second, the arms themselves. An arm exists because the tag needs treatment other than the fallback's
- the tag is a container, or the emitter will not keep it, or something about this instruction is
decided per instruction rather than per tag. The first two answers come from the tables; the third
is written here, because a tag that has an arm and belongs to neither table is a decision nobody
recorded. Registering it costs a line and forces the question to be answered once.

Finally, TagSets names the hard-coded debug arms with mirror tables so its comptime audit
can fail the build when an arm and its table disagree. A mirror that stops equaling its table
would drop that failure silently, so every pair is reconciled here too.

A fourth question guards the comptime audit itself. Every `[_]Air.Inst.Tag{...}` set in `TagSets`
needs a uniqueness pin -- its own `assertUnique`, or an `assertSubset` that names it as the subset,
which checks the subset for repeats before comparing members. A set whose pin disappears still
compiles: `contains` erases duplicates, so the set answers the same questions while its membership
no longer means one thing, and the next subset/disjoint audit reads the corrupted table. The set
names come from the declarations and the pins from the `comptime` block, so neither side is a list
kept here.

Usage:
    python3 work/gates/check-tag-placement.py [--file src/z_lowering.zig]
"""

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from expression_facts import Expressions  # noqa: E402
from zig_source_ast_client import SourceAstError  # noqa: E402


# Tags with an arm in `emitBody` that belong to neither table above it. An arm exists for a third
# reason beyond "container" and "not a register value": the decision is per instruction rather than
# per tag. Each entry names why, so the list cannot grow without someone saying what the arm does.
EXCEPTIONS = {
    # A store whose value a call site already delivered into that destination carries no code, so the
    # arm asks `store_filled` per instruction instead of treating the tag uniformly.
    "store": "per-instruction `store_filled` check",
    "store_safe": "per-instruction `store_filled` check",
    # The re-dispatch of a loop switch: write this case's operand into the switch's slot and jump
    # back to the head. The pass creates it, so no table above knows the tag; `store_filled` decides
    # per instruction whether a call site already wrote that slot, in which case the arm is the jump.
    "switch_dispatch": "loop-switch re-dispatch the pass lays down itself",
    # A user load the prologue forwarded to an earlier load has no code of its own; the arm asks
    # `alloc_forwarded_loads` per instruction instead of treating the tag uniformly.
    "load": "per-instruction `alloc_forwarded_loads` check",
}


def normalized(tag: str) -> str:
    """Return a tag's semantic name: no leading dot, no quotes a keyword needs."""
    tag = tag.strip()
    if tag.startswith("."):
        tag = tag[1:]
    if tag.startswith('@"') and tag.endswith('"'):
        return tag[2:-1]
    return tag


def tag_list(record, source, name):
    """Return the tags of the root `name` array literal, read from the index.

    The declaration and the literal inside it are both facts, so a reflowed table or a comment
    quoting a tag changes nothing here. A declaration the index does not publish is a shape change,
    and saying so beats answering an empty set that every comparison then accepts.
    """
    matches = [decl for decl in record["root_declarations"] if decl["name"] == name and not decl["is_import"]]
    if len(matches) != 1:
        raise SystemExit(f"{name}: expected one root declaration, found {len(matches)}")
    expressions = Expressions(record, source)
    literals = [
        fact
        for fact in expressions.of_kind(matches[0]["span"], "array_literal")
        if expressions.text(fact["base"]) == "Air.Inst.Tag"
    ]
    if len(literals) != 1:
        raise SystemExit(f"{name}: expected one `[_]Air.Inst.Tag{{...}}` literal, found {len(literals)}")
    return {normalized(part) for part in expressions.parts(literals[0])}


def tag_set_names(record, source):
    """Return every root declaration initialized with a `[_]Air.Inst.Tag{...}` literal.

    The names come from the declarations, not from a list here: a tag set added to `TagSets` is a
    new name, and a check that spelled the sets out would go stale exactly when it matters.
    """
    expressions = Expressions(record, source)
    names: list[str] = []
    for declaration in record["root_declarations"]:
        if declaration["is_import"] or declaration["kind"] != "const":
            continue
        # The set *is* the literal: an inferred `const` publishes its initializer as `type_span`,
        # so the match is the declaration whose initializer is the array literal and not a
        # declaration that merely contains one (a test block, a factory's body).
        type_span = declaration["type_span"]
        literals = [
            fact
            for fact in expressions.of_kind(declaration["span"], "array_literal")
            if expressions.text(fact["base"]) == "Air.Inst.Tag"
            and fact["span"]["start"] == type_span["start"]
            and fact["span"]["end"] == type_span["end"]
        ]
        if literals:
            names.append(declaration["name"])
    return names


def unique_pins(record, source):
    """Return the set names the file-scope `comptime` blocks pin unique.

    Two calls pin one: `assertUnique` names the set directly, and `assertSubset` checks its own
    subset for repeats before comparing members, so the subset argument is a pin too. The pins are
    what make a duplicated member a build failure, so a set that loses its pin loses the only
    check that its membership means one thing. Reading the calls out of the `comptime` block's
    span keeps the question structural: a commented-out call is not a call.
    """
    expressions = Expressions(record, source)
    pinned: set[str] = set()
    for declaration in record["root_declarations"]:
        if declaration["kind"] != "comptime":
            continue
        for call in expressions.calls_named(declaration["span"], "assertUnique"):
            args = expressions.parts(call)
            if len(args) != 2:
                continue
            pinned.add(args[0].strip().strip('"'))
        for call in expressions.calls_named(declaration["span"], "assertSubset"):
            args = expressions.parts(call)
            if len(args) != 4:
                continue
            pinned.add(args[0].strip().strip('"'))
    return pinned


def arm_tags(record, source, function_name):
    """Return the tags named by the arms of one function's `emitBody`-shaped switches.

    The arms are the switch cases the parser saw, so a label is a label: a dotted path wrapped onto
    its own line is a case's own expression, a comment quoting `.foo` is not a case, and a multi-item
    arm carries all of its labels.

    Every switch in the function contributes, because the body answers a tag twice: the wide switch
    names the arms that emit, and the fallback arm hand-decides a handful of tags in a switch of its
    own (`AirView.tagOf(self.sema, inst)`). Reading only the widest switch called those fallback tags
    unanswered and reported eight of them as drift, which is why the union is the answer rather than
    one switch.
    """
    functions = [function for function in record["functions"] if function["name"] == function_name]
    if len(functions) != 1:
        raise SystemExit(f"{function_name}: expected one declaration, found {len(functions)}")
    switches = [
        switch for switch in record["switches"] if switch["function"] == functions[0]["id"]
    ]
    if not switches:
        raise SystemExit(f"{function_name} has no indexed switch")
    return {
        normalized(label)
        for switch in switches
        for case in switch["cases"]
        for label in case["labels"]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    args = parser.parse_args()

    try:
        source_set = lowering_sources.load(args.file)
        record = source_set.record
        source = source_set.source
        declared = tag_list(record, source, "non_register")
        containers = tag_list(record, source, "body_container")
        answered = arm_tags(record, source, "emitBody")
        mirror_tables = {
            "no_op_debug_arm": "emits_nothing",
            "kept_void_debug_arm": "kept_void",
            "emitted_debug_arm": "emitted_debug_record",
        }
        mirrors = {name: tag_list(record, source, name) for name in mirror_tables}
        tables = {name: tag_list(record, source, name) for name in mirror_tables.values()}
    except SourceAstError as error:
        print(f"FAIL: {error}")
        return 1
    if not answered:
        print("no arm labels parsed out of emitBody: the check cannot answer")
        return 1
    missing = sorted(declared - answered)
    if missing:
        print("TagSets.non_register members with no arm in emitBody: %s" % ", ".join(missing))
        print("a tag the pass declares it will not keep must be answered by name, not passed through")
        return 1
    exceptions = set(EXCEPTIONS)
    overlap = sorted(exceptions & (declared | containers))
    if overlap:
        print("a declared exception is also in a tag table: %s" % ", ".join(overlap))
        return 1
    unrecorded = sorted(answered - declared - containers - exceptions)
    if unrecorded:
        print("emitBody arms with no recorded reason: %s" % ", ".join(unrecorded))
        print("an arm means the tag is a container, is not kept in a register, or is decided per")
        print("instruction -- say which, in the table above or in this check's exception list")
        return 1
    stale = sorted(exceptions - answered)
    if stale:
        print("declared exceptions with no arm in emitBody: %s" % ", ".join(stale))
        return 1
    for mirror_name, table_name in sorted(mirror_tables.items()):
        mirror, table = mirrors[mirror_name], tables[table_name]
        if mirror != table:
            print(f"{mirror_name} and {table_name} disagree: "
                  f"{', '.join(sorted(mirror ^ table))}")
            print("the comptime pin in TagSets.zig would stop guarding this arm silently")
            return 1
    tag_sets = set(tag_set_names(record, source))
    pinned = unique_pins(record, source)
    unpinned = sorted(tag_sets - pinned)
    if unpinned:
        print("tag sets with no `assertUnique` pin in a file-scope `comptime` block: %s"
              % ", ".join(unpinned))
        print("a duplicated member would change what the set answers without failing the build")
        return 1
    orphan_pins = sorted(pinned - tag_sets)
    if orphan_pins:
        print("`assertUnique` pins naming no tag set: %s" % ", ".join(orphan_pins))
        return 1
    print("every tag set is pinned unique: %s" % " ".join(sorted(tag_sets)))
    print(
        "emitBody arms accounted for: %d = %d container + %d non-register + %d declared exception(s)"
        % (len(answered), len(answered & containers), len(answered & declared), len(answered & exceptions))
    )
    print("every non-register tag has an arm: %s" % " ".join(sorted(declared)))
    print("debug arm mirrors agree with their tables: %s" % " ".join(sorted(mirror_tables)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
