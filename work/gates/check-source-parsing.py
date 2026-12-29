#!/usr/bin/env python3
"""Check that tools answer Zig source-shape questions through the AST bridge.

Scans work/ for brace counters, indent-based scope guesses, text-matched `zfn` declarations, and
fixed-window call bounds. `work/source-ast/`, `lib/strip_comments.py` and this checker are the
explicit exceptions. Reading lines for prose or non-Zig data is out of scope.

Usage:
    python3 work/gates/check-source-parsing.py [--root DIR] [--list]
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

TOOL_ROOT = pathlib.Path("work")
# The bridge itself, and the one module that is about text rather than structure. Both walk
# characters on purpose, and both say so in the file.
EXEMPT = (
    pathlib.Path("work/source-ast"),
    pathlib.Path("work/lib/strip_comments.py"),
    # This checker spells the patterns it forbids, so it is the one file whose text must hold them.
    pathlib.Path("work/gates/check-source-parsing.py"),
)

# (name, pattern, what to use instead). A pattern names a shape, not a spelling, so a rewrite that
# keeps the shape is still caught.
VIOLATIONS = (
    (
        "brace counting per line",
        r"count\(\s*[\"']\{[\"']\s*\)[^\n]*count\(\s*[\"']\}[\"']\s*\)"
        r"|count\(\s*[\"']\}[\"']\s*\)[^\n]*count\(\s*[\"']\{[\"']\s*\)",
        "read the body's span from the index (`functions[].body_span`, `containers[].span`,"
        " `cases[].target_span`) instead of counting braces",
    ),
    (
        "function scope anchored at column 0",
        r're\.compile\(\s*r?[\"\']\^\\s\*\(\?:pub\\s\+\)\?fn',
        "select the function by name from `record[\"functions\"]`, and resolve the enclosing scope"
        " by the innermost `body_span` that holds the offset",
    ),
    (
        "body extent guessed from the next same-indent line",
        r"cur\s*<=\s*indent",
        "use the function's `body_span`; a method's arms sit at the same indent as the next"
        " method's `fn`, so indentation cannot mark the end of a body",
    ),
    (
        "a hand-maintained brace depth",
        r"depth\s*\+=\s*[^\n]*count\(|depth\s*-=\s*[^\n]*count\(",
        "read the span from the index (`functions[].body_span`, `containers[].span`,"
        " `cases[].target_span`); a brace inside a format string or a doc comment moves the"
        " counter, and the shifted window still reads as a function",
    ),
    (
        "a call's extent taken from a fixed line window",
        r"range\(\s*\w+\s*,\s*(?:min\(\s*)?\w+\s*\+\s*\d+",
        "use the call fact's own `span`; a window of following lines reads the next call's"
        " arguments as this one's, and a call ending in `});` instead of `);` runs the window on",
    ),
    (
        "a zfn declaration matched as text",
        r"\\bzfn\\s\+\(\?:\[\^\)\]",
        "filter `record[\"functions\"]` on `is_zfn`, which the index reads off the source keyword",
    ),
)


def parse_args(argv):
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--root", default=None,
                        help="repository root to scan from (default: this repository)")
    parser.add_argument("--list", action="store_true", help="print every file scanned")
    return parser.parse_args(argv)


def scan_files(root):
    """Return the Python sources under work/, minus the data trees and exempt tools."""
    base = root / TOOL_ROOT
    if not base.is_dir():
        return []
    files = []
    for path in sorted(base.glob("**/*.py")):
        relative = path.relative_to(root)
        # cache/log/tmp hold run products and scratch, not source the gate can judge.
        if len(relative.parts) > 1 and relative.parts[1] in ("cache", "log", "tmp"):
            continue
        if any(str(relative).startswith(str(exempt)) or relative == exempt for exempt in EXEMPT):
            continue
        files.append(path)
    return files


def scan(root, files):
    """Return [(path, lineno, name, instead)] for every re-implementation found.

    One report per site, not one per pattern: two patterns can describe the same line (a depth
    accumulator fed by `count("{")` is both "brace counting per line" and "a hand-maintained brace
    depth"), and repeating the same file and line under two names reads as two defects.
    """
    found = {}
    for path in files:
        text = path.read_text()
        for name, pattern, instead in VIOLATIONS:
            for match in re.finditer(pattern, text):
                lineno = text.count("\n", 0, match.start()) + 1
                found.setdefault((path.relative_to(root).as_posix(), lineno), (name, instead))
    return sorted(
        (path, lineno, name, instead)
        for (path, lineno), (name, instead) in found.items()
    )


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    root = pathlib.Path(args.root).resolve() if args.root else REPO_ROOT
    files = scan_files(root)
    if not files:
        print(f"FAIL tools: no Python tool under {root / TOOL_ROOT} (nothing to scan)",
              file=sys.stderr)
        return 1
    if args.list:
        for path in files:
            print(f"  {path.relative_to(root).as_posix()}")

    found = scan(root, files)
    for path, lineno, name, instead in found:
        print(f"FAIL re-implemented source parsing: {path}:{lineno}: {name}", file=sys.stderr)
        print(f"     instead: {instead}", file=sys.stderr)
    if found:
        print(
            f"source parsing: {len(found)} re-implementation(s) over {len(files)} tool(s);"
            " docs/conventions.md section 2.2 names work/source-ast/",
            file=sys.stderr,
        )
        return 1

    print(f"source parsing OK: {len(files)} tool(s), no hand-written Zig structure")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
