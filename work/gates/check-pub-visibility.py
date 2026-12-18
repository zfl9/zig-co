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
definition is not a use). A member fact is evidence only when its receiver resolves to the
declaration or cannot be resolved: a receiver that resolves to another declaration is not a use of
this one, so `PointerFlow.Placement` is not evidence for the same-named container in another file.
Resolution is required everywhere, nested declarations included, because Zig's grammar already fixes
how each kind is named: a static function, a container, and a `const`/`var` member are spelled
`Namespace.name` at any depth (`instance.staticFn()` and `instance.entries` do not compile). The
resolver follows an alias to what it binds, including the namespace a builder's `return struct`
introduces, so `pub const Exposed = Builder(void)` makes `Exposed.visit()` a use of that literal's
`visit`.

Four shapes stay conservative. The first two are function-local bindings the index cannot type.
The first parameter type decides whether a function is a method: a pointer or value of its own
namespace (or `anytype`, which method call syntax still type-checks) keeps the name-only fallback
because a method-call receiver such as `writer.appendInst(...)` has no inferred local type. A member
*read* off a local also counts: Zig refuses it on a value, so a local receiver of a read is a type
alias or a `comptime` type parameter and may name the declaration. The third is a namespace-level
`const`/`var` -- at the file root or directly in a container, both ordinary namespace scopes to Zig
-- whose declared type the index cannot resolve (a call initializer, a relative alias, a type
outside the indexed set): `value.method(...)` through it may name this declaration, so the fact is
kept by name. The fourth is a decl literal call (`.name(args...)`), whose expected type selects the
namespace and is not in these facts: its empty-receiver call fact keeps a same-named static function
on an exposed container; non-call `.name` literals stay ignored because enum literals and struct
designators resolve no declaration. When the declared type resolves (the annotation, or the initializer of an inferred
declaration, read in the file that declares the value), the member is classified strictly like a
`Namespace.member` receiver. A nested `pub`
is additionally kept only when the owner container can leave the file through a public signature,
field, or root alias; a member's own header cannot expose its owner, and a generic function
returning a type exposes its body through a public alias even though the index cannot name that
container. The closure follows a field's type text through a root alias to the type-building
function that alias calls, so a private factory's `return struct`, reached as a field type of an
exposed container, counts as reachable: a consumer can hold and call it without naming it. Nested `const`/`var` declarations are audited from the member facts, which publish their
owner and span.
`work/audit-pub-visibility.py --apply` removes the reported tokens and re-audits.

The file-root alias is a root declaration, not a container: the index publishes its declaration
span but not the initializer it is bound to, so the gate reads the span the index hands it
(`const Foo = @This()`). An importer already gets that type from `@import("Foo.zig")`, so
publishing the alias only adds a second name to the surface. Other file-root `pub const`/`pub var`
declarations (the split's data tables and layout constants) are audited from the same span: a
public root declaration starts at `pub`, so the visibility is the span's first token.

Usage: python3 work/gates/check-pub-visibility.py [--facade PATH] [--refs DIR]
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
