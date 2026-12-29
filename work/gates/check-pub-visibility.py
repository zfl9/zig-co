#!/usr/bin/env python3
"""Gate: every `pub` in the lowering pass is named by a file other than its own.

Uses the declaration analysis in `work/lib/pub_visibility.py`: a name counts only when another file
resolves it as a member or callee, with documented conservative fallbacks and owner-exposure checks
for nested declarations. File-root `@This()` aliases and root const/var declarations are audited
from declaration spans. `work/audit-pub-visibility.py --apply` removes reported tokens.

Usage: python3 work/gates/check-pub-visibility.py [--facade PATH] [--refs DIR]
Exit status: 0 minimal surface, 1 surplus reported, 2 index error.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

TOOL_DIR = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL_DIR / "lib"))
sys.path.insert(0, str(TOOL_DIR / "source-ast"))

import pub_visibility  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError  # noqa: E402


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--facade", type=pathlib.Path, default=pub_visibility.DEFAULT_FACADE)
    parser.add_argument("--refs", type=pathlib.Path, default=pub_visibility.DEFAULT_REFS)
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        audit = pub_visibility.analyze(args.facade, args.refs)
        root_aliases = audit.root_aliases
    except SourceAstError as error:
        print(f"pub visibility: FAIL -- {error}", file=sys.stderr)
        return 2

    if not audit.candidates and not root_aliases:
        print(f"pub visibility: OK  files={audit.files} declarations={audit.declarations}")
        return 0
    for decl in audit.candidates:
        print(f"{decl.path.relative_to(REPO_ROOT)}:{decl.line}: pub {decl.kind} `{decl.name}` "
              f"is named by no other file")
    for alias in root_aliases:
        print(f"{alias.path.relative_to(REPO_ROOT)}:{alias.line}: file-root alias `{alias.name}` "
              f"is pub; importers already get this type from the file itself")
    print(f"pub visibility: FAIL -- {len(audit.candidates)} declaration(s) and "
          f"{len(root_aliases)} file-root alias(es) wear the module's export surface without a "
          f"caller; `work/audit-pub-visibility.py --apply` removes the tokens")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
