#!/usr/bin/env python3
"""Gate: every `pub` in the lowering pass is named by a file other than its own.

Zig has no package-level privacy, so a file's export surface is exactly its `pub` declarations.
With no gate, the surface only grows: a helper moved into the pass keeps the `pub` it was written
with, and nothing distinguishes it from an entry point the rest of the compiler actually calls.
The declaration still compiles, still passes every behavioural gate, and a reader planning a change
cannot tell which half of the file is the contract.

The verdict comes from the source index's expression facts: a declaration is named by another file
when that file selects its identifier as a member or callee. Comments and string literals cannot
keep a declaration public, and a call fact produced by a function declaration header is dropped (a
definition is not a use). The audit is one-sided by construction -- a same-named member of another
type keeps the declaration public -- so a red row is a real surplus rather than a judgement call.
`work/tools/audit-pub-visibility.py --apply` removes the reported tokens and re-audits.

The file-root alias is the one shape the index cannot see: a container is recorded by its literal
body, and `@This()` has none. An importer already gets that type from `@import("Foo.zig")`, so
publishing `const Foo = @This();` only adds a second name to the surface. That half is a text
pattern with a fixed shape (column-0 `pub const Foo = @This();`), checked here rather than left out.

Usage: python3 work/tools/gates/check-pub-visibility.py [--facade PATH] [--refs DIR]
Exit status is 0 when the surface is minimal, 1 when a surplus is reported, 2 on an index error.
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
        root_aliases = pub_visibility.public_root_aliases(args.facade)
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
              f"is pub; importers already get this type from `@import(\"{alias.path.name}\")`")
    print(f"pub visibility: FAIL -- {len(audit.candidates)} declaration(s) and "
          f"{len(root_aliases)} file-root alias(es) wear the module's export surface without a "
          f"caller; `work/tools/audit-pub-visibility.py --apply` removes the tokens")
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
