#!/usr/bin/env python3
"""Require every tag the operand walker handles to be classified for alloc storage.

`OperandWalker.visit` is the pass's own operand walk. It decodes every `Air.Inst.Tag` through the
`InstSchema` form tables, so its coverage is the upstream tag set; the `walk` gate keeps those
forms in step with upstream's `Air/Liveness.zig`, so a tag upstream adds shows up there in the same
change. Two tables then answer what the walk means for an address tracked from an `.alloc`:
`AllocStorage.useRole` answers the role when the tag alone decides it, and `Flow.classify` answers
the site-dependent half (a `load`, a `store`, a call). A tag in neither table falls through
`useRole`'s `else => .escape`.

That fallthrough is the fail-closed direction on purpose -- the alloc's storage is promoted into the
frame even though nothing escaped it -- so a miss costs frame bytes and never a wrong load. It is
also silent: no test changes verdict, and the only reading that moves is a placement count nobody
diffs per tag.
A new pointer-shaped instruction therefore keeps the tracked alloc's storage on the stack by default
and nothing says the decision was never made.

So the gate reconciles the gap against a reviewed allowlist and refuses both directions:

  * a tag no form arm classifies while neither table names it is red, unless it is listed with a
    reason -- the moment to decide whether the tag can carry an address derived from an alloc at
    all;
  * an allowlisted tag that the gap no longer contains is red, because the baseline only shrinks: a
    tag taught a role leaves a line that reads as a live decision.

The reason codes are the only vocabulary the file accepts, so an entry cannot become a shrug:

  value    the tag's references are values (an address is a pointer, and this tag does not take one);
  no-ref   the payload holds a type, a body index, a nav index or nothing -- no value reference;
  flow     a container, branch or terminator: its references are bodies, labels and conditions;
  fork-tag a z-dialect tag the pass expands or lays down itself;
  escape   an address can appear here, and the fail-closed `.escape` is the intended verdict.

An `escape` entry may also be taught to `useRole`'s escape arm instead; the line then has to leave
this file in the same change, which is the ratchet doing its job.

The union above is not enough for the two halves of the tag decision. A tag can stay in
`useRole`'s `null` arm while its detail arm in `Flow.classify` is deleted; the tag is still in the
classified union, so the gate stays green until a corpus reaches the missing arm and hits the ICE.
The gate therefore also compares the `null` arm's tag set with `Flow.classify`'s arms directly and
refuses either direction of drift.

Usage:
    python3 work/tools/gates/check-role-coverage.py [--file src/z_lowering.zig] [--air src/Air.zig]
                                                   [--allowlist PATH]
"""

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from air_facts import air_tag_docs  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    SourceText,
    innermost_container,
    load_file,
)

DEFAULT_ALLOWLIST = pathlib.Path(__file__).resolve().parent / "role-coverage-allowlist.txt"

# The two tables that classify the tags. The container is part of the identity, not decoration: a
# later bare `classify` helper would otherwise be read as the site-dependent table. `None` means the
# declaration sits outside every container, which is how the generic walker's methods are indexed.
TABLES = (("useRole", None), ("classify", "Flow"))
CONDITION = "tag"

# The reason vocabulary the allowlist may use; each code is defined in the file's header and in this
# gate's docstring. A wrong spelling is an error rather than an inert comment.
REASONS = frozenset({"value", "no-ref", "flow", "fork-tag", "escape"})


def normalized(tag: str) -> str:
    """Return a tag's semantic name: no leading dot, no quotes a keyword needs."""
    tag = tag.strip()
    if tag.startswith("."):
        tag = tag[1:]
    if tag.startswith('@"') and tag.endswith('"'):
        return tag[2:-1]
    return tag


def one_function(record, name, container):
    """Return the one function with this name and container, or fail naming the count."""
    functions = []
    for function in record["functions"]:
        if function["name"] != name:
            continue
        owner = innermost_container(record, function["span"])
        if (owner["name"] if owner else None) != container:
            continue
        functions.append(function)
    if len(functions) != 1:
        where = "file scope" if container is None else container
        raise SourceAstError(f"{name} ({where}): expected one declaration, found {len(functions)}")
    return functions[0]


def tag_set(record, source, name, container, all_tags, target=None):
    """Return the tags the function's `switch (tag)` arms name.

    A nested switch on the same identifier answers another question (a tracked state), and the
    outermost one is the table. Every label must be an `Air.Inst.Tag`, so a typo cannot read as a
    tag the walker covers. A `target` restricts the answer to arms whose expression collapses to
    that text, which is how the `null` half of `useRole` is read without guessing line windows.
    """
    function = one_function(record, name, container)
    switches = [
        switch
        for switch in record["switches"]
        if switch["function"] == function["id"]
        and switch["parent"] is None
        and source.collapsed(switch["condition_span"]) == CONDITION
    ]
    if len(switches) != 1:
        raise SourceAstError(f"{name}: expected one top-level switch on `{CONDITION}`, found {len(switches)}")
    tags = {
        normalized(label)
        for case in switches[0]["cases"]
        if target is None or source.collapsed(case["target_span"]) == target
        for label in case["labels"]
    }
    unknown = tags - all_tags
    if unknown:
        raise SourceAstError(f"{name} names tags upstream does not declare: %s" % ", ".join(sorted(unknown)))
    return tags


def allowlist_entries(path):
    """Return {tag: reason} from the allowlist, failing on a malformed or unclassified line."""
    try:
        text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise SourceAstError(f"{path}: cannot read the allowlist ({error.strerror})") from error
    entries = {}
    for number, line in enumerate(text.splitlines(), start=1):
        text = line.strip()
        if not text or text.startswith("#"):
            continue
        if "#" not in text:
            raise SourceAstError(f"{path}:{number}: every entry needs a reason after `#`")
        tag, reason = (part.strip() for part in text.split("#", 1))
        if not reason:
            raise SourceAstError(f"{path}:{number}: {tag} has an empty reason")
        if reason not in REASONS:
            raise SourceAstError(
                f"{path}:{number}: {tag} uses reason {reason!r}, not one of {', '.join(sorted(REASONS))}"
            )
        if tag in entries:
            raise SourceAstError(f"{path}:{number}: {tag} is listed twice")
        entries[tag] = reason
    return entries


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    parser.add_argument("--air", type=pathlib.Path, default=REPO_ROOT / "src/Air.zig")
    parser.add_argument("--allowlist", type=pathlib.Path, default=DEFAULT_ALLOWLIST)
    args = parser.parse_args()

    try:
        source_set = lowering_sources.load(args.file)
        record = source_set.record
        source = source_set.source
        all_tags = set(air_tag_docs(load_file(args.air)))
        # The walk decodes every tag through the schema forms, so its coverage is the whole
        # upstream set; the `walk` gate is what holds the forms and liveness together.
        reference = all_tags
        classified = set()
        for table in TABLES:
            classified |= tag_set(record, source, *table, all_tags)
        state_dependent = tag_set(record, source, "useRole", None, all_tags, target="null")
        detail = tag_set(record, source, "classify", "Flow", all_tags)
        allowlist = allowlist_entries(args.allowlist)
    except SourceAstError as error:
        print(f"FAIL: {error}")
        return 1

    gap = reference - classified
    missing = sorted(gap - set(allowlist))
    stale = sorted(set(allowlist) - gap)

    if missing:
        print("tags the operand walker covers with no role and no allowlist line: %s" % ", ".join(missing))
        print("each one falls through `useRole`'s `else` to `.escape`, which moves the tracked alloc's storage into the frame")
        print("teach it a role in `useRole` or `Flow.classify`, or list it in %s with a reason" % args.allowlist.name)
        return 1
    if stale:
        print("allowlisted tags with no remaining gap: %s" % ", ".join(stale))
        print("the baseline only shrinks: drop the line, or restore the classification it stood for")
        return 1

    missing_detail = sorted(state_dependent - detail)
    extra_detail = sorted(detail - state_dependent)
    if missing_detail:
        print("state-dependent tags with no `Flow.classify` detail arm: %s" % ", ".join(missing_detail))
        print("the role table sends them to the state table, where a missing arm is an ICE")
        return 1
    if extra_detail:
        print("detail arms for tags `useRole` already decides by tag alone: %s" % ", ".join(extra_detail))
        print("remove the unreachable arm, or move the tag into `useRole`'s `null` group")
        return 1

    print(
        "role coverage: %d walked, %d classified, %d state-dependent, %d allowlisted (of %d upstream tags)"
        % (len(reference), len(classified), len(state_dependent), len(gap), len(all_tags))
    )
    if classified - reference:
        print(
            "note: %d classified tag(s) the walker does not cover: %s"
            % (len(classified - reference), ", ".join(sorted(classified - reference)))
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
