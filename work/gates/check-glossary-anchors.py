#!/usr/bin/env python3
"""Check that the code anchors in docs/glossary.md still name real symbols.

The glossary promises that every entry points at a function or constant a reader can grep for.
Refactors rename and delete those symbols, and the table then lies silently: a reader follows an
anchor, finds nothing, and loses trust in the whole table. This tool extracts every backticked
token from the glossary, discards the ones that are not code anchors (retired decision and
slice labels, R_-prefixed resume notation), and checks the rest against the declarations the pass
sources actually make.

A dotted token is checked as a path, not by its last segment. `AllocStorage.useRole` has to name a
`useRole` declared inside `AllocStorage`, so moving a declaration into a namespace without updating
the anchor is reported. The path is resolved against the source index the AST bridge emits: it
publishes every container with its parent, and every declaration written directly in a container
body, so a declaration's dotted path is read rather than guessed. A function's local is not one of
those declarations -- `Outer.loc` for a `const loc` inside a function of `Outer` names nothing --
which is what keeps a moved declaration from staying alive through an unrelated local of the same
name. A token whose first segment names no container in the searched sources falls back to the
word-boundary search, which is what keeps `Air.Inst.Tag`, `std.debug.assert` and the
`coro.outside.frame` citation working: they name declarations in modules this tool does not index.

The check is deliberately one-directional: it reports anchors that no longer exist, never a source
symbol that the glossary forgot, because coverage of a prose table is not something a script can
judge.

Blind spots, by construction:
  * a token the fallback path checks survives anywhere in the searched files, even when the entry
    means a different symbol that happens to share the name;
  * matching is by word boundary, so a deleted symbol whose name survives inside another
    identifier is not reported;
  * only the searched files are consulted, so an anchor that moved elsewhere reads as stale;
  * a cell that lists several tokens inside one pair of backticks is not extracted as anchors;
  * the section that records retired names is history, not anchors, and is skipped -- an
    anchor is only checked from the top of the file down to that heading;
  * the check is a report, not a proof: a name that is mentioned on purpose -- a retired term kept
    for history, say -- is reported too, so the exit code says whether any anchor went stale, and a
    reader distinguishes an intended mention from a real one;
  * a path whose first segment is a local variable rather than a container (the prose writing
    `task.state.resuming`, say) takes the fallback and is checked by its last segment.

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
    anchor_text, _, _ = text.partition(RECORD_HEADING)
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
