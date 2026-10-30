#!/usr/bin/env python3
"""Keep the no-return arms of `genBody` in step with the terminator contract.

The pass plants `z_label` blocks behind terminators, so an arm that emits one and returns straight
away leaves the instructions the pass placed after it unemitted. That is a truncated body, not a
rejection: the function still compiles and the follower label block is simply never filled, which is
why the rule needs a gate instead of a review habit.

Eleven arms consult `zTerminatorFollowedByLabel` and return only when it says no. Three do not, each
with its reason written beside it: `br` and `repeat` carry no same-body followers in the shapes the
pass produces, and `switch_dispatch` is rewritten away in every body that could still carry one. The
split is a rule the compiler does not enforce -- a new no-return arm compiles fine with the wrong
half of it, and the wrong half is the quiet one.

So the gate counts both halves and refuses a count it was not written for. Adding an arm means
deciding which half it belongs to and updating the numbers here, which is the moment to read the
three reasons above rather than infer them.

Usage:
    python3 work/tools/gates/check-terminator-arms.py [--file src/codegen/llvm.zig]
"""
import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT, anchor  # noqa: E402 (sibling helper, located by its own marker)

FN_START = re.compile(r"\s*fn genBody\(")
NEXT_FN = re.compile(r"^\s{4}(?:pub )?fn \w+\(")
DIRECT_ARM = re.compile(r"^ {16}\.(\w+)\s+=>\s+return self\.air\w+\(inst\),$")
BARE_RETURN = re.compile(r"^\s+return;$")
CALLSITE = "zTerminatorFollowedByLabel(air_tags, body, i)"

# The arms that emit a terminator and return without asking whether the pass planted a label
# behind it. Each one's justification is written beside the arm itself.
SKIPPING_TAGS = {"br", "repeat", "switch_dispatch"}
CONSULTING_COUNT = 11


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src/codegen/llvm.zig"))
    args = parser.parse_args()

    text = Path(args.file).read_text()
    lines = text.splitlines()

    start = next((i for i, line in enumerate(lines) if FN_START.match(line)), None)
    if start is None:
        print("check-terminator-arms: `genBody` not found", file=sys.stderr)
        return 1
    end = next((i for i in range(start + 1, len(lines)) if NEXT_FN.match(lines[i])), len(lines))
    span = lines[start:end]

    problems = []
    skipping = {DIRECT_ARM.match(line).group(1) for line in span if DIRECT_ARM.match(line)}
    if skipping != SKIPPING_TAGS:
        problems.append(f"no-return arms that skip the terminator check are {sorted(skipping)}, "
                        f"expected {sorted(SKIPPING_TAGS)}")

    callsites = text.count(CALLSITE)
    if callsites != CONSULTING_COUNT:
        problems.append(f"{callsites} arms consult the terminator check, expected {CONSULTING_COUNT}")

    bare = sum(1 for line in span if BARE_RETURN.match(line))
    if bare != callsites:
        problems.append(f"{callsites} arms consult the terminator check but {bare} end in a bare "
                        f"`return;`: an arm that consults it then returns unconditionally guards nothing")

    if problems:
        print("check-terminator-arms: FAIL", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        return 1

    print(f"check-terminator-arms: {CONSULTING_COUNT} consulting arms, "
          f"{len(SKIPPING_TAGS)} skipping arms ({', '.join(sorted(SKIPPING_TAGS))})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
