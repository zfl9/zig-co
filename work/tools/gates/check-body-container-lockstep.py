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

Usage:
    python3 work/tools/gates/check-body-container-lockstep.py [--file src/z_lowering.zig]
"""
import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

FN_START = re.compile(r"^\s*(?:pub )?fn (\w+)\(")
ARM = re.compile(r"^\s*(\.[A-Za-z_@\"].*?)=>\s*")
SWITCH_TAGS = {"switch_br", "loop_switch_br"}
EXPANDS = ("emitChild(", "emitBody(", "emitSwitch(")


def fn_span(lines: list[str], name: str) -> tuple[int, int] | None:
    """Line range of one function body, from its `fn` line to the line before the next one.

    Returns None when no `fn` line declares `name`: one caller follows a delegated call, and a
    method that is not in this file is simply not one of the delegates. Every caller that needs the
    function checks for None itself rather than catching an exit.
    """
    start = None
    for index, line in enumerate(lines):
        match = FN_START.match(line)
        if match and match.group(1) == name:
            start = index
            break
    if start is None:
        return None
    depth = 0
    opened = False
    for index in range(start, len(lines)):
        depth += lines[index].count("{") - lines[index].count("}")
        opened = opened or "{" in lines[index]
        if opened and depth <= 0:
            return start, index
    raise SystemExit("function %s is unterminated" % name)


def arms(lines: list[str], span: tuple[int, int], selector: str) -> list[tuple[set[str], str]]:
    """Bodies of a switch's arms, keyed by the tag set each arm names."""
    start, end = span
    switch_line = None
    for index in range(start, end):
        if re.search(r"switch \(%s\)" % re.escape(selector), lines[index]):
            switch_line = index
            break
    if switch_line is None:
        raise SystemExit("switch (%s) not found in the given span" % selector)
    found = []
    index = switch_line + 1
    while index < end:
        match = ARM.match(lines[index])
        if not match:
            index += 1
            continue
        tags = set(re.findall(r"\.@?\"?([A-Za-z_]\w*)\"?", match.group(1)))
        body = []
        index += 1
        while index < end and not ARM.match(lines[index]):
            body.append(lines[index])
            index += 1
        found.append((tags, "\n".join(body)))
    return found


def required_span(lines: list[str], name: str) -> tuple[int, int]:
    """The span of a function this check is about; a missing or unterminated one fails the gate."""
    span = fn_span(lines, name)
    if span is None:
        raise SystemExit("function %s not found" % name)
    return span


def expands(lines: list[str], body: str) -> bool:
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
    for match in re.finditer(r"self\.(\w+)\(", body):
        helper = fn_span(lines, match.group(1))
        if helper is None:
            continue
        if any(marker in "\n".join(lines[helper[0] : helper[1]]) for marker in EXPANDS):
            return True
    return False


def tag_list(lines: list[str], name: str) -> set[str]:
    """The tags of a `const <name> = [_]Air.Inst.Tag{ ... };` list."""
    start = None
    for index, line in enumerate(lines):
        if re.search(r"const %s = \[_\]Air\.Inst\.Tag\{" % name, line):
            start = index
            break
    if start is None:
        raise SystemExit("tag list %s not found" % name)
    text = ""
    for line in lines[start:]:
        text += line
        if "};" in line:
            break
    return set(re.findall(r"\.@?\"?([A-Za-z_]\w*)\"?", text.split("{", 1)[1]))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", default=str(REPO_ROOT / "src/z_lowering.zig"), type=Path)
    args = parser.parse_args()

    lines = args.file.read_text().splitlines()
    listed = tag_list(lines, "container")
    checks: set[str] = set()
    for tags, body in arms(lines, required_span(lines, "childrenOf"), "tags[inst_idx]"):
        checks |= tags
    # The callers expand a switch's arms one by one, because a switch holds one body per case and
    # `childrenOf`'s two slots cannot. Both walks have to do it, or one of them skips the arms.
    special = set()
    for name in ("checkLoweredAir", "checkEmitOrder"):
        span = required_span(lines, name)
        text = "\n".join(lines[span[0] : span[1]])
        missing = sorted(tag for tag in SWITCH_TAGS if "== .%s" % tag not in text)
        if missing:
            print("%s does not expand %s" % (name, ", ".join(missing)))
            return 1
        special |= SWITCH_TAGS
    checks |= special

    emits: set[str] = set()
    for tags, body in arms(lines, required_span(lines, "emitBody"), "inst_tag"):
        if expands(lines, body):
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
