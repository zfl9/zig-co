#!/usr/bin/env python3
"""Require every tag the emitter singles out to be accounted for.

Two questions, both about `emitBody` and the tag tables above it.

First, `non_register_tags` lists the tags the flat emitter does not keep in a register. Each of them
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

Usage:
    python3 work/tools/gates/check-tag-placement.py [--file src/z_lowering.zig]
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

FN_START = re.compile(r"^\s*fn (\w+)\(")
TAG = re.compile(r"\.@?\"?([A-Za-z_]\w*)\"?")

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
}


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
    a label; identifiers inside bodies and comments never are. A line that begins with `.{` is not a
    label but the argument of a call `zig fmt` wrapped onto its own line: a struct literal holds a
    dotted field access rather than a tag, and reading it once turned `tagOf(self.sema, inst)` into a
    tag named `sema`. Comments are cut first, and for a one-line arm only the text before `=>` is
    read, because the body may hold a dotted path of its own (`std.debug.assert(...)`) that is not a
    tag at all.
    """
    found: set[str] = set()
    for line in lines[span[0] : span[1]]:
        stripped = line.split("//")[0].strip()
        if stripped.startswith(".{"):
            continue
        if not stripped.startswith("."):
            continue
        label = stripped.split("=>")[0] if "=>" in stripped else stripped
        found |= set(TAG.findall(label))
    return found


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    args = parser.parse_args()

    lines = args.file.read_text().splitlines()
    declared = tag_list(lines, "non_register_tags")
    containers = tag_list(lines, "container_tags")
    answered = arm_tags(lines, fn_span(lines, "emitBody"))
    if not answered:
        print("no arm labels parsed out of emitBody: the check cannot answer")
        return 1
    missing = sorted(declared - answered)
    if missing:
        print("non_register_tags members with no arm in emitBody: %s" % ", ".join(missing))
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
    print(
        "emitBody arms accounted for: %d = %d container + %d non-register + %d declared exception(s)"
        % (len(answered), len(answered & containers), len(answered & declared), len(answered & exceptions))
    )
    print("every non-register tag has an arm: %s" % " ".join(sorted(declared)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
