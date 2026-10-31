#!/usr/bin/env python3
"""Keep source comments from pointing at a doc file instead of stating the rule.

The z-dialect sources explain *why* a shape is handled the way it is. A comment that says
"see docs/<file>.md, section X" looks like documentation and is the opposite: the reader has to leave
the code to learn the rule, and the pointer rots when the doc is reorganized. D23 swept the tree for
this shape once, D44 found two sites that grew back (both written by patches meant to fix something
else, days apart), which is the signature of a rule that only lives in a reviewer's head.

The rule this gate enforces: a comment in the compiler sources states the rule itself -- which
constraint, which clause, what goes wrong -- and never names a file under this repository's `docs/`.

Scope: every `*.zig` under `src`, plus `lib/std/ztask.zig` (ours). Files
upstream shares are in scope too: the gate matches the basenames under `docs/`, which only this repo
uses, so an upstream comment naming upstream's own documentation (`docs/LangRef.html`,
`docs/protocol-v2`, ...) stays silent while a z comment pointing at a design doc does not.

Blind spots, by construction:
  * prose that alludes to a doc without naming a file ("the design notes say ...") passes, as does a
    bare directory mention (`docs/`) -- neither names the rule to read;
  * the basename set is read from `docs/` at run time, so a mention of a doc whose file is gone
    passes: there is nothing left to match it against, and the rename is what the mention should not
    have needed;
  * a path assembled at run time by string concatenation is not seen;
  * only `.zig` files are read: build scripts and `.sh` wrappers may name a doc where it is the
    subject of the command.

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
EXTRA_FILES = (pathlib.Path("lib/std/ztask.zig"),)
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
