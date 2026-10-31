#!/usr/bin/env python3
"""Check that the code anchors in docs/glossary.md still name real symbols.

The glossary promises that every entry points at a function or constant a reader can grep for.
Refactors rename and delete those symbols, and the table then lies silently: a reader follows an
anchor, finds nothing, and loses trust in the whole table. This tool extracts every backticked
token from the glossary, discards the ones that are not code anchors (retired decision and
slice labels, R_-prefixed resume notation), and checks the rest against the pass sources. A
dotted token is checked by its last segment, so `Sema.getZTaskInfo` looks for getZTaskInfo.

The check is deliberately one-directional: it reports anchors that no longer exist, never a source
symbol that the glossary forgot, because coverage of a prose table is not something a script can
judge.

Blind spots, by construction:
  * a token that survives anywhere in the searched files passes, even when the entry means a
    different symbol that happens to share the name;
  * matching is by word boundary, so a deleted symbol whose name survives inside another
    identifier is not reported;
  * only the searched files are consulted, so an anchor that moved elsewhere reads as stale;
  * a cell that lists several tokens inside one pair of backticks is not extracted as anchors;
  * the section that records retired names is history, not anchors, and is skipped -- an
    anchor is only checked from the top of the file down to that heading;
  * a name that is mentioned on purpose -- a retired term kept for history, say -- is reported too,
    which is why the tool prints rather than fails.

Usage:
    check-glossary-anchors.py [--glossary <file>] [--source <file>]... [--allow <name>]...

Defaults are anchored at the repository root (lib/repo.py), not at the caller's working directory:
work/gates.sh runs from wherever it was invoked, and the same files must be checked either way.
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

DEFAULT_SOURCES = (
    REPO_ROOT / "src/z_lowering.zig",
    REPO_ROOT / "src/Zcu.zig",
    REPO_ROOT / "src/Air.zig",
    REPO_ROOT / "src/Sema.zig",
    REPO_ROOT / "lib/std/ztask.zig",
)

# Tokens that are labels or notation rather than symbols: retired decision or slice ids,
# and the R_-prefixed resume-label notation the prose uses.
LABEL = re.compile(r"^[A-Z][A-Za-z]?[0-9][A-Za-z]?$")
NOTATION = re.compile(r"^R_[A-Za-z]+$")
TOKEN = re.compile(r"`([A-Za-z_][A-Za-z0-9_.]*)`")

# The glossary records retired names below this heading; those are history, not anchors. The
# literal is the heading text it has to find in a Chinese document, so it is data, not prose.
RECORD_HEADING = "## 历史代号"


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--glossary", default=REPO_ROOT / "docs/glossary.md")
    parser.add_argument("--source", action="append", default=[], help="add a file to search (repeatable)")
    parser.add_argument("--allow", action="append", default=[], help="anchor to treat as intentional (repeatable)")
    return parser.parse_args(argv)


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    sources = list(DEFAULT_SOURCES) + args.source
    text = pathlib.Path(args.glossary).read_text(encoding="utf-8")
    anchor_text, _, _ = text.partition(RECORD_HEADING)
    haystack = "\n".join(pathlib.Path(p).read_text(encoding="utf-8") for p in sources)

    allowed = set(args.allow)
    anchors = set(TOKEN.findall(anchor_text))
    stale = []
    for anchor in sorted(anchors):
        if anchor in allowed or LABEL.match(anchor) or NOTATION.match(anchor):
            continue
        name = anchor.rsplit(".", 1)[-1]
        if not re.search(r"\b" + re.escape(name) + r"\b", haystack):
            stale.append(anchor)

    print(f"anchors={len(anchors)} searched={len(sources)} stale={len(stale)}")
    for anchor in stale:
        print(f"stale anchor: {anchor}")
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
