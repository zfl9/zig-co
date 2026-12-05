#!/usr/bin/env python3
"""Run the gate-teeth sweep from the Python implementation.

The shell wrapper owns the scratch directory, cache trimming, cache exports and run directory;
this entry only takes those paths, discovers case modules, and hands the selected teeth to the
runner.
"""

from __future__ import annotations

import argparse
import importlib
import pathlib
import sys

sys.dont_write_bytecode = True

HERE = pathlib.Path(__file__).resolve().parent
TOOLS = HERE.parent
TOOL_ROOT = HERE.parents[1]
for entry in (HERE, TOOL_ROOT / "lib", TOOL_ROOT / "source-ast"):
    sys.path.insert(0, str(entry))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from fixtures import Fixtures  # noqa: E402
from runner import CASES, run  # noqa: E402

NAMES_FILE = HERE / "case-names.txt"


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scratch", required=True, type=pathlib.Path,
                        help="scratch root supplied by the shell wrapper")
    parser.add_argument("--log-dir", required=True, type=pathlib.Path,
                        help="run directory supplied by the shell wrapper")
    parser.add_argument("--only", default="",
                        help="comma-separated case names; default runs every registered tooth")
    parser.add_argument("--list", action="store_true", help="print registered case names and exit")
    parser.add_argument("--check-names", action="store_true",
                        help="assert the registered names match case-names.txt")
    return parser.parse_args(argv)


def load_cases() -> None:
    for path in sorted(HERE.glob("cases_*.py")):
        importlib.import_module(path.stem)


def registered_names() -> list[str]:
    return list(CASES)


def check_names() -> int:
    expected = NAMES_FILE.read_text().splitlines()
    actual = registered_names()
    if expected == actual:
        print(f"sweep names OK: {len(actual)} case(s)")
        return 0
    for name in sorted(set(expected) - set(actual)):
        print(f"sweep names: missing case {name}", file=sys.stderr)
    for name in sorted(set(actual) - set(expected)):
        print(f"sweep names: unregistered in snapshot {name}", file=sys.stderr)
    return 1


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    load_cases()

    if args.list:
        print("\n".join(registered_names()))
        return 0
    if args.check_names:
        return check_names()

    selected = [CASES[name] for name in registered_names()]
    if args.only:
        wanted = set(args.only.split(","))
        unknown = sorted(wanted - set(CASES))
        if unknown:
            print(f"sweep: unknown case(s): {', '.join(unknown)}", file=sys.stderr)
            return 2
        selected = [entry for entry in selected if entry.name in wanted]

    ctx = Fixtures(args.scratch, REPO_ROOT, TOOLS)
    return run(selected, ctx, args.log_dir)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
