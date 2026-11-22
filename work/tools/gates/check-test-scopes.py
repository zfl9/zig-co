#!/usr/bin/env python3
"""Gate: every lowering test declaration is written at file scope.

The facade's test block creates each module's root type, and that scan is what registers the
module's file-scope tests. A test nested in a container has no such guarantee: the container can
stop being analyzed while the file stays imported, and the test drops out of `test-unit` with no
red gate and no failing case. `test-registration` checks the import list; this gate checks the
other half, using the source index's owner fact rather than indentation or brace counting.

It also cross-checks the bridge's two lists: the file-scope entries in `test_declarations` must be
exactly the `test` entries in `root_declarations`, so an index change cannot silently reclassify a
root test as nested or hide one from both views.

Usage: python3 work/tools/gates/check-test-scopes.py [--facade PATH]
Exit status is 0 when every test is at file scope and both views agree, 1 on a scope problem, and
2 on an index or shape error.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, SourceText, load_files  # noqa: E402

DEFAULT_FACADE = REPO_ROOT / "src" / "z_lowering.zig"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--facade", type=pathlib.Path, default=DEFAULT_FACADE)
    return parser.parse_args(argv)


def pass_paths(facade: pathlib.Path) -> list[pathlib.Path]:
    internal_dir = facade.with_suffix("")
    if not internal_dir.is_dir():
        raise SourceAstError(f"{facade}: no internal directory at {internal_dir}")
    paths = [facade, *sorted(internal_dir.glob("*.zig"))]
    if len(paths) < 2:
        raise SourceAstError(f"{internal_dir}: no internal modules")
    return paths


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    facade = pathlib.Path(args.facade).resolve()
    try:
        paths = pass_paths(facade)
        records = load_files([str(path) for path in paths])
    except SourceAstError as error:
        print(f"test scopes: cannot run -- {error}", file=sys.stderr)
        return 2

    problems: list[str] = []
    test_count = 0
    for path in paths:
        record = records[str(path)]
        source = SourceText(path, record)
        try:
            label = path.relative_to(REPO_ROOT)
        except ValueError:
            label = path
        tests = record["test_declarations"]
        test_count += len(tests)

        root_spans = {
            declaration["span"]["start"]
            for declaration in record["root_declarations"]
            if declaration["kind"] == "test"
        }
        published_spans = {
            test["span"]["start"]
            for test in tests
            if test.get("container_id") is None
        }
        if root_spans != published_spans:
            problems.append(
                f"{label}: root test spans disagree: root_declarations={len(root_spans)}, "
                f"test_declarations={len(published_spans)}"
            )

        for test in tests:
            if test.get("container_id") is None:
                continue
            name = test.get("name") or "<unnamed>"
            problems.append(
                f"{label}:{source.line_of(test['span']['start'])}: test {name} is nested in a container"
            )

    for problem in problems:
        print(f"test scopes: FAIL -- {problem}", file=sys.stderr)
    if problems:
        print(f"test scopes: FAIL ({len(problems)} problem(s))", file=sys.stderr)
        return 1
    print(f"test scopes: OK files={len(paths)} tests={test_count}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
