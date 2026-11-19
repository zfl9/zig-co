#!/usr/bin/env python3
"""Gate: every internal lowering module is imported by the facade's test block.

Resolving a declaration of a file creates the file's root type and scans its namespace, and that
scan is what registers the file's `test` declarations. The facade's `test` block evaluates one
`@import` per internal module, and that is the only mechanism that puts those tests into
`test-unit`; an unused file-scope `const m = @import("m.zig")` is never analyzed, so the module's
tests silently disappear from the suite while every case stays green.

The import list is hand-written, so it can drop a module the same way it dropped 37 tests once
(92 -> 55). This gate derives the internal file set from the directory and reads the test block's
`@import` calls from the source index's call facts, so a new module without a registration line is
red instead of a smaller unit count nobody compares.

Usage: python3 work/tools/gates/check-test-registration.py [--facade PATH]
Exit status is 0 when every internal module is registered, 1 when the sets differ, 2 on an index
or shape error.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_file  # noqa: E402

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--facade", type=pathlib.Path, default=DEFAULT_FACADE)
    return parser.parse_args(argv)


def internal_modules(facade: pathlib.Path) -> set[str]:
    """Return the facade directory's Zig files as paths relative to the facade's parent."""
    internal_dir = facade.with_suffix("")
    if not internal_dir.is_dir():
        raise SourceAstError(f"{facade}: no internal directory at {internal_dir}")
    modules = {f"{facade.stem}/{path.name}" for path in internal_dir.glob("*.zig")}
    if not modules:
        raise SourceAstError(f"{internal_dir}: no internal modules")
    return modules


def test_spans(record: dict) -> list[dict[str, int]]:
    """Return the spans of the facade's top-level `test` declarations."""
    return [
        declaration["span"]
        for declaration in record["root_declarations"]
        if declaration["kind"] == "test"
    ]


def registered_modules(
    facade: pathlib.Path, record: dict, source: SourceText, spans: list[dict[str, int]]
) -> set[str]:
    """Return the `@import` paths of the facade's test blocks, restricted to its internal directory."""
    prefix = f"{facade.stem}/"
    registered: set[str] = set()
    for fact in record["token_facts"]:
        if fact["kind"] != "call" or source.slice(fact["name"]) != "@import":
            continue
        span = fact["span"]
        if not any(
            block["start"] <= span["start"] and span["end"] <= block["end"] for block in spans
        ):
            continue
        literals = fact["arg_literals"]
        if len(literals) != 1 or not literals[0]["complete"]:
            raise SourceAstError(
                f"{facade}:{source.line_of(span['start'])}: a test @import path is not one "
                "complete string literal; the registration cannot be read"
            )
        text = source.slice(literals[0]["span"])
        if len(text) < 2 or text[0] != '"' or text[-1] != '"':
            raise SourceAstError(
                f"{facade}:{source.line_of(span['start'])}: a test @import argument is not a "
                f"string literal: {text!r}"
            )
        literal = text[1:-1]
        if literal.startswith(prefix):
            registered.add(literal)
    return registered


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    facade = pathlib.Path(args.facade)
    try:
        record = load_file(str(facade))
        source = SourceText(facade, record)
        expected = internal_modules(facade)
        spans = test_spans(record)
        if not spans:
            print(f"test registration: FAIL -- {facade} has no top-level test block", file=sys.stderr)
            return 2
        actual = registered_modules(facade, record, source, spans)
    except SourceAstError as error:
        print(f"test registration: FAIL -- {error}", file=sys.stderr)
        return 2

    missing = sorted(expected - actual)
    extra = sorted(actual - expected)
    if missing or extra:
        for module in missing:
            print(f"{facade}: {module} is not imported by the facade test block")
        for module in extra:
            print(f"{facade}: test block imports {module}, which is not an internal module")
        print(f"test registration: FAIL -- {len(missing)} missing, {len(extra)} extra")
        return 1
    print(f"test registration: OK  modules={len(expected)} imports={len(actual)}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
