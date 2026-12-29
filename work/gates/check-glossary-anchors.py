#!/usr/bin/env python3
"""Check that code anchors in docs/glossary.md name existing declarations.

Extracts backticked code tokens from the glossary and resolves dotted paths against the source
index, with a word-boundary fallback for declarations outside the indexed files. The check is
one-directional: unused source symbols are not reported.

Usage:
    check-glossary-anchors.py [--glossary <file>] [--source <file>]... [--allow <name>]...
"""

import argparse
import pathlib
import re
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError, declarations, load_files  # noqa: E402

DEFAULT_SOURCES = (
    REPO_ROOT / "src/Zcu.zig",
    REPO_ROOT / "src/Air.zig",
    REPO_ROOT / "src/Sema.zig",
    REPO_ROOT / "lib/std/co.zig",
    # The glossary records two frontend-side rows whose symbols live in the AstGen pair: a
    # result location (its `Loc` labels, the forwarding gate, the initializer writers) is not a
    # pass concept, and leaving these files out let such anchors pass on the word-boundary
    # fallback -- they would rot silently the day the function they name is renamed.
    REPO_ROOT / "lib/std/zig/AstGen.zig",
    REPO_ROOT / "lib/std/zig/AstRlAnnotate.zig",
)

# Tokens that are labels or notation rather than symbols: short decision or slice ids and the
# R_-prefixed resume-label notation.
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


def declared_paths(sources, lowering):
    """Return the dotted paths the given sources declare, read from the AST bridge's index.

    A failure here is the tool refusing to answer rather than a stale anchor: a glossary whose
    anchors cannot be resolved would report every dotted token as stale, which reads as a table full
    of rot instead of a broken instrument.

    `lowering` is the pass set the caller already loaded: `lowering_sources.load()` reads and
    indexes the whole pass on every call, and asking it twice for the same answer cost more than the
    rest of this check together.
    """
    try:
        records = load_files(sources)
    except SourceAstError as error:
        raise SystemExit(f"the source index could not be read: {error}") from error
    paths: set[str] = set(declarations(lowering.record))
    for record in records.values():
        paths |= declarations(record)
    return paths


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    sources = list(DEFAULT_SOURCES) + args.source
    text = pathlib.Path(args.glossary).read_text(encoding="utf-8")
    anchor_text = text
    lowering = lowering_sources.load()
    haystack = "\n".join(pathlib.Path(p).read_text(encoding="utf-8") for p in sources)
    haystack += "\n" + lowering.source.text
    declared = declared_paths(sources, lowering)
    # The root names a container declares at the top level. A token whose first segment is one of
    # them is a path into this tree and is resolved as a path; anything else names a declaration in
    # a module the bridge was not pointed at, and the fallback answers it.
    roots = {path.split(".")[0] for path in declared}

    allowed = set(args.allow)
    anchors = set(TOKEN.findall(anchor_text))
    # The fallback asks one question per anchor -- does this identifier occur in the searched text
    # -- and a word-boundary regex over the whole haystack answers it by rescanning every byte, so
    # a few hundred anchors cost seconds. Tokenizing once answers the same question: an identifier
    # occurs as a word exactly when some maximal word run equals it, which is also what `\b` means
    # in Python's Unicode mode.
    words = set(re.findall(r"\w+", haystack))
    stale = []
    for anchor in sorted(anchors):
        if anchor in allowed or LABEL.match(anchor) or NOTATION.match(anchor):
            continue
        if anchor in declared:
            continue
        first = anchor.split(".")[0]
        if "." in anchor and first in roots:
            # A path into this tree: the whole path has to be declared. Resolving only the last
            # segment let a moved declaration keep its anchor, which is the drift this arm exists
            # to catch.
            stale.append(anchor)
            continue
        name = anchor.rsplit(".", 1)[-1]
        if name not in words:
            stale.append(anchor)

    print(f"anchors={len(anchors)} searched={len(sources)} declared={len(declared)} stale={len(stale)}")
    for anchor in stale:
        print(f"stale anchor: {anchor}")
    return 1 if stale else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
