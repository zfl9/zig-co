#!/usr/bin/env python3
"""Keep compiler comments from pointing at docs files instead of stating the rule.

Scans the fork's compiler Zig sources for Markdown basenames that exist under `docs/`, leaving
upstream comments about docs files outside this repository's docs directory alone.

Usage:
    check-source-doc-refs.py [--root DIR] [--list]
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

SRC_DIR = pathlib.Path("src")
EXTRA_FILES = (pathlib.Path("lib/std/co.zig"),)
# An anchor: the biggest z-dialect file, and the one the rule was written for. If the glob or the root
# is wrong, the scan comes back empty and every check passes, which is the failure mode this floor
# exists to stop. Both are relative to the root being scanned, so a scratch tree handed to --root is
# checked against its own files rather than silently mixed with the repository's.
ANCHOR = pathlib.Path("src/z_lowering.zig")

DOC_DIR = pathlib.Path("docs")
MD_NAME = re.compile(r"\b([A-Za-z0-9_.-]+\.md)\b")


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", default=None, help="repository root to scan from (default: this repository)")
    parser.add_argument("--list", action="store_true", help="print every file scanned")
    return parser.parse_args(argv)


def doc_names(root):
    """Return the basenames of the docs living under `docs/` (recursive)."""
    base = root / DOC_DIR
    if not base.is_dir():
        return set()
    return {path.name for path in base.glob("**/*.md")}


def scan_files(root):
    """Return the source files to scan, sorted."""
    files = sorted((root / SRC_DIR).glob("**/*.zig"))
    files.extend(root / extra for extra in EXTRA_FILES if (root / extra).is_file())
    return files


def scan(root, names, files):
    """Return [(path, lineno, name)] for every reference to a doc of this repo."""
    found = []
    for path in files:
        text = path.read_text()
        for lineno, line in enumerate(text.splitlines(), 1):
            for match in MD_NAME.finditer(line):
                if match.group(1) in names:
                    found.append((path.relative_to(root).as_posix(), lineno, match.group(1)))
    return found


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    root = pathlib.Path(args.root).resolve() if args.root else REPO_ROOT
    names = doc_names(root)
    files = scan_files(root)
    if args.list:
        for path in files:
            print(f"  {path.relative_to(root).as_posix()}")
    if not names:
        print(f"FAIL docs: no *.md under {root / DOC_DIR} (nothing to match against)", file=sys.stderr)
        return 1
    if (root / ANCHOR) not in files:
        print(f"FAIL scope: {ANCHOR} is not in the scan set", file=sys.stderr)
        return 1

    found = scan(root, names, files)
    for path, lineno, name in found:
        print(f"FAIL doc reference in source: {path}:{lineno}: {name}", file=sys.stderr)
        print(
            "     write the rule into the comment (which constraint, what goes wrong), not the file",
            file=sys.stderr,
        )
    if found:
        print(
            f"source doc refs: {len(found)} occurrence(s) over {len(files)} source file(s)"
            f" against {len(names)} doc(s)",
            file=sys.stderr,
        )
        return 1

    print(f"source doc refs OK: 0 occurrence(s) over {len(files)} source file(s), {len(names)} doc(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
