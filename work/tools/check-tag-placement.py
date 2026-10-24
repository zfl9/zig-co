#!/usr/bin/env python3
"""Require every tag the emitter calls "not a register value" to be answered by name.

`non_register_tags` lists the tags the flat emitter does not keep in a register. Each of them has a
place in `emitBody`: an arm of its own, or a name in the fallback arm's refusal list. That is not an
accident of how the switch happens to be written -- it is the claim the set makes. A tag in the set
that has no arm falls through to the fallback, which carries an unrecognised instruction verbatim to
the backend. For a value instruction that is the correct answer; for one the pass has already
declared it will not keep, it means the pass believes someone else will handle it and nobody was
told. A fork pseudo-instruction (`z_spawn`, `z_task_ty`) reaching the backend unexpanded is exactly
this shape of silence.

So the check is a subset: every member of `non_register_tags` must appear as an arm tag somewhere in
`emitBody`'s span, counting the fallback arm's inner switch. Writing the arm is cheap and it is what
makes the decision visible; an arm that only exists to say "nothing here" still counts, because it
is a statement rather than a fall-through.

Usage:
    python3 work/tools/check-tag-placement.py [--file work/zig-src/src/z_lower.zig]
"""

import argparse
import pathlib
import re
import sys

FN_START = re.compile(r"^\s*fn (\w+)\(")
TAG = re.compile(r"\.@?\"?([A-Za-z_]\w*)\"?")


def fn_span(lines: list[str], name: str) -> tuple[int, int]:
    """Line range of one function body, from its `fn` line to the line before the next one."""
    start = None
    for index, line in enumerate(lines):
        match = FN_START.match(line)
        if match and match.group(1) == name:
            start = index
            break
    if start is None:
        raise SystemExit("function %s not found" % name)
    depth = 0
    opened = False
    for index in range(start, len(lines)):
        depth += lines[index].count("{") - lines[index].count("}")
        opened = opened or "{" in lines[index]
        if opened and depth <= 0:
            return start, index
    raise SystemExit("function %s is unterminated" % name)


def tag_list(lines: list[str], name: str) -> set[str]:
    """The tags of a `const <name> = [_]Air.Inst.Tag{ ... };` list."""
    for index, line in enumerate(lines):
        if re.search(r"const %s = \[_\]Air\.Inst\.Tag\{" % name, line):
            body = ""
            for later in lines[index:]:
                body += later
                if "};" in later:
                    break
            return set(TAG.findall(body.split("{", 1)[1]))
    raise SystemExit("tag list %s not found" % name)


def arm_tags(lines: list[str], span: tuple[int, int]) -> set[str]:
    """Tags named by an arm label: a line (or the start of a group of lines) beginning with `.`.

    Arm labels start at the beginning of the statement, so a stripped line that begins with a dot is
    a label; identifiers inside bodies and comments never are. Comments are cut first, so a tag name
    mentioned in prose cannot count as an arm.
    """
    found: set[str] = set()
    for line in lines[span[0] : span[1]]:
        stripped = line.split("//")[0].strip()
        if stripped.startswith("."):
            found |= set(TAG.findall(stripped))
    return found


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=pathlib.Path("work/zig-src/src/z_lower.zig"))
    args = parser.parse_args()

    lines = args.file.read_text().splitlines()
    declared = tag_list(lines, "non_register_tags")
    answered = arm_tags(lines, fn_span(lines, "emitBody"))
    if not answered:
        print("no arm labels parsed out of emitBody: the check cannot answer")
        return 1
    missing = sorted(declared - answered)
    if missing:
        print("non_register_tags members with no arm in emitBody: %s" % ", ".join(missing))
        print("a tag the pass declares it will not keep must be answered by name, not passed through")
        return 1
    print("every non-register tag has an arm: %s" % " ".join(sorted(declared)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
