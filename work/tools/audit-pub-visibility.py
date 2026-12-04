#!/usr/bin/env python3
"""Report and remove `pub` on lowering-pass declarations no other file names.

The verdict is `work/tools/lib/pub_visibility.py`'s: a declaration is reported only when no other
file selects its identifier as a member or callee. A member whose receiver resolves to a different
declaration is not a use of this one. A function whose first parameter is its own namespace's value
or pointer keeps the name-only fallback for method call syntax. A **namespace-level `const`/`var`**
(file root or inside a container -- both are ordinary namespace scopes to Zig) also holds a value:
when its declared type resolves (the annotation, or the initializer of an inferred declaration),
`value.method(...)` is classified strictly like `Namespace.method(...)`; when the type cannot be
resolved, the member is kept by name, because the value may be an instance of the audited container
or a namespace alias. A static function, a container, or a namespace-level `const`/`var` needs a
resolved namespace selector otherwise, so an unresolved receiver keeps a method public but not an
unrelated root `alloc`. A nested `pub` needs both a qualifying use elsewhere and an owner container
that a public declaration exposes; the member's own header cannot expose its owner, and the
exposure follows a field's type text through a root alias to the factory that builds the type. Functions,
containers, and root and nested `const`/`var` declarations are audited; the file-root `@This()`
alias has its own check.
`work/tools/gates/check-pub-visibility.py` runs the same analysis without the rewrite; this tool is
the `--apply` half.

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
        aliases = audit.root_aliases
    except SourceAstError as error:
        print(f"pub visibility: cannot run -- {error}", file=sys.stderr)
        return 2

    for decl in audit.candidates:
        print(f"unnecessary pub  {decl.path.relative_to(REPO_ROOT)}:{decl.line}  "
              f"{decl.kind} {decl.name}")
    for alias in aliases:
        print(f"unnecessary pub  {alias.path.relative_to(REPO_ROOT)}:{alias.line}  "
              f"file-root alias {alias.name}")
    if args.verbose:
        for (path, name), other in sorted(audit.evidence.items()):
            print(f"kept             {path.relative_to(REPO_ROOT)}  {name}  <- "
                  f"{other.relative_to(REPO_ROOT)}")

    total = len(audit.candidates) + len(aliases)
    if not args.apply:
        print(f"pub visibility: {total} declaration(s) named only inside their own file")
        return 1 if total else 0

    removed = pub_visibility.apply([*audit.candidates, *aliases])

    # Reload through the source index: the same verdict on the rewritten tree is the proof that the
    # rewrite changed exactly the reported tokens, not merely that the bytes went somewhere.
    remaining = pub_visibility.analyze(args.facade, args.refs)
    remaining_aliases = remaining.root_aliases
    if remaining.candidates or remaining_aliases:
        for decl in remaining.candidates:
            print(f"STILL PUBLIC     {decl.path.relative_to(REPO_ROOT)}:{decl.line} {decl.name}")
        for alias in remaining_aliases:
            print(f"STILL PUBLIC     {alias.path.relative_to(REPO_ROOT)}:{alias.line} {alias.name}")
        print(f"pub visibility: {len(remaining.candidates) + len(remaining_aliases)} "
              f"declaration(s) still need a rewrite", file=sys.stderr)
        return 2
    paths = {decl.path for decl in (*audit.candidates, *aliases)}
    print(f"pub visibility: removed {total} pub token(s) ({removed} byte(s)) "
          f"from {len(paths)} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
