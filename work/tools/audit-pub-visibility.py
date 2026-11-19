#!/usr/bin/env python3
"""Report and remove `pub` on lowering-pass declarations no other file names.

The verdict is `work/tools/lib/pub_visibility.py`'s: a declaration is reported only when no other
file selects its identifier as a member or callee, so the rewrite removes only what the source
index proves unused. `work/tools/gates/check-pub-visibility.py` runs the same analysis without the
rewrite; this tool is the `--apply` half.

Usage:
    python3 work/tools/audit-pub-visibility.py [--facade PATH] [--refs DIR] [--apply] [-v]

Exit status is 1 when unneeded `pub` remains without `--apply` (so the tool can be used as a
check), 0 when the tree is clean or the rewrite succeeded, 2 on a usage or index error.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

TOOL_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOL_DIR / "lib"))
sys.path.insert(0, str(TOOL_DIR / "source-ast"))

import pub_visibility  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError  # noqa: E402


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--facade", type=pathlib.Path, default=pub_visibility.DEFAULT_FACADE,
                        help="lowering pass facade (the internal directory is its sibling)")
    parser.add_argument("--refs", type=pathlib.Path, default=pub_visibility.DEFAULT_REFS,
                        help="tree searched for files that name a pass declaration")
    parser.add_argument("--apply", action="store_true",
                        help="remove the reported `pub` tokens (default: report only)")
    parser.add_argument("-v", "--verbose", action="store_true",
                        help="also names the file that keeps each declaration public")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        audit = pub_visibility.analyze(args.facade, args.refs)
    except SourceAstError as error:
        print(f"pub visibility: cannot run -- {error}", file=sys.stderr)
        return 2

    for decl in audit.candidates:
        print(f"unnecessary pub  {decl.path.relative_to(REPO_ROOT)}:{decl.line}  "
              f"{decl.kind} {decl.name}")
    if args.verbose:
        for (path, name), other in sorted(audit.evidence.items()):
            print(f"kept             {path.relative_to(REPO_ROOT)}  {name}  <- "
                  f"{other.relative_to(REPO_ROOT)}")

    if not args.apply:
        print(f"pub visibility: {len(audit.candidates)} declaration(s) named only inside their "
              f"own file")
        return 1 if audit.candidates else 0

    removed = pub_visibility.apply(audit.candidates)

    # Reload through the source index: the same verdict on the rewritten tree is the proof that the
    # rewrite changed exactly the reported tokens, not merely that the bytes went somewhere.
    remaining = pub_visibility.analyze(args.facade, args.refs)
    if remaining.candidates:
        for decl in remaining.candidates:
            print(f"STILL PUBLIC     {decl.path.relative_to(REPO_ROOT)}:{decl.line} {decl.name}")
        print(f"pub visibility: {len(remaining.candidates)} declaration(s) still need a rewrite",
              file=sys.stderr)
        return 2
    print(f"pub visibility: removed {len(audit.candidates)} pub token(s) ({removed} byte(s)) "
          f"from {len({decl.path for decl in audit.candidates})} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
