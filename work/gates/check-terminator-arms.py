#!/usr/bin/env python3
"""Check that `genBody` keeps the flat-body terminator contract.

In the flat main body each terminator is followed by the next block's `z_label`; an arm that
returns after emitting a terminator without asking `isFlatMainBody` leaves following blocks
unemitted. The gate counts the consulting arms and intentional skips, and reads the function span
from the source index rather than indentation.

Usage:
    python3 work/gates/check-terminator-arms.py [--file src/codegen/llvm.zig]
"""
import argparse
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_file  # noqa: E402

FUNCTION = "genBody"
DIRECT_ARM = re.compile(r"^ {16}\.(\w+)\s+=>\s+return self\.air\w+\(inst\),$")
BARE_RETURN = re.compile(r"^\s+return;$")
CALLSITE = "if (self.isFlatMainBody(body)) continue;"

# The arms that emit a terminator and return without asking whether the pass inserted a label
# behind it. Each one's justification is written beside the arm itself.
SKIPPING_TAGS = {"br", "repeat", "switch_dispatch"}
CONSULTING_COUNT = 12


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--file", default=str(REPO_ROOT / "src/codegen/llvm.zig"))
    args = parser.parse_args()

    text_path = Path(args.file)
    try:
        record = load_file(text_path)
    except SourceAstError as error:
        print(f"check-terminator-arms: {error}", file=sys.stderr)
        return 1
    source = SourceText(text_path, record)
    matches = [function for function in record["functions"] if function["name"] == FUNCTION]
    if len(matches) != 1:
        print(f"check-terminator-arms: expected one {FUNCTION}, found {len(matches)}",
              file=sys.stderr)
        return 1

    # The body span, not the next `fn` line: the arms inside a method start at the same indent as
    # the method that follows it, so an indentation rule cannot tell the end of this body from the
    # start of the next declaration.
    body = source.slice(matches[0]["body_span"])
    lines = body.splitlines()

    problems = []
    skipping = {DIRECT_ARM.match(line).group(1) for line in lines if DIRECT_ARM.match(line)}
    if skipping != SKIPPING_TAGS:
        problems.append(f"no-return arms that skip the terminator check are {sorted(skipping)}, "
                        f"expected {sorted(SKIPPING_TAGS)}")

    # Counted inside the body: a call from another function is not an arm of this one.
    callsites = body.count(CALLSITE)
    if callsites != CONSULTING_COUNT:
        problems.append(f"{callsites} arms consult the terminator check, expected {CONSULTING_COUNT}")

    bare = sum(1 for line in lines if BARE_RETURN.match(line))
    if bare != callsites:
        problems.append(f"{callsites} arms consult the terminator check but {bare} end in a bare "
                        f"`return;`: an arm that consults it then returns unconditionally guards nothing")
    if "hasZLabelFollower" in body:
        problems.append("the retired follower lookup still appears in genBody; the shape check "
                        "belongs to EmittedBody and the backend assertion lives in airZLabel")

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
