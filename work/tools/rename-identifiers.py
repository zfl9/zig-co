#!/usr/bin/env python3
"""Rename identifiers in a source file from an explicit old->new table.

A bad batch rename is indistinguishable from a working one until much later, so this tool is
deliberately strict and refuses to write unless every invariant below holds:

  * each old name must be declared in the target file (`fn`/`zfn`/`const`/`var`, optionally `pub`
    and one of `inline`/`noinline`/`extern`/`export`) unless --allow-undeclared is given: a cross-file
    call site is not a declaration, and neither is a shell or Python binding, which this reader
    does not parse. --allow-undeclared drops that one check and keeps every other proof;
  * each old name must occur at least once, and no new name may occur anywhere in the file
    (no collision with an existing symbol or a half-finished rename);
  * no new name may be a Zig keyword, and both sides must look like identifiers;
  * the two name sets must be disjoint, so no replacement feeds another;
  * every replacement is bounded by non-identifier characters, so neither a longer identifier
    that merely contains the old name nor a partial prefix is ever touched;
  * the rewritten text must be byte-identical to the input after mapping the new names back
    (and the input after mapping the old names forward), which proves that nothing else on any
    line changed -- a hit inside a string literal or in prose that must stay put is caught;
  * with --allow-merge, several old spellings of one concept may fold into a name the file
    already uses. That rewrite is not invertible, so the proof changes shape: every old and new
    name is collapsed to one sentinel on both sides and the results must be equal, every old
    name must be gone, and every target must account for exactly its old occurrences plus the
    ones folded into it. Together they pin every byte and every identifier just as tightly;
  * an optional line scope (`--scope-lines START:END`) rewrites only that inclusive slice, and
    the same proof runs inside the slice while the prefix and suffix must remain byte-identical.
    This names a scope-local binding without renaming every other binding with the same spelling.
  * the write goes through a same-directory temporary file plus os.replace, so a failure never
    leaves a partially written file behind.

Two modes answer different halves of one discipline. The first rewrites one file and proves it left
nothing else on its lines alone; the second proves the old name is gone from the repository, which
the first cannot see. A rename is only complete once both hold: a reference left behind in tooling or
a test header is not a stale string, it is an anchor that reads as live and silently stops matching.
A record whose subject *is* a rename (a naming-review note, or a quoted third-party excerpt under
research/) is the one legitimate exception, named explicitly with --except rather than assumed.
`docs/discussions/**` is otherwise swept like every other doc: it is maintained, not frozen.

Usage:
    rename-identifiers.py --file src/z_lowering.zig --map oldName=newName [--dry-run]
    rename-identifiers.py --file src/z_lowering.zig --map slot=first_reason --scope-lines 125:127
    rename-identifiers.py --file src/z_lowering.zig --map state_ptr_idx=state_ptr_inst,state_ptr=state_ptr_inst --allow-merge
    rename-identifiers.py --verify-sweep zIce,zGateFail [--except research/]
    rename-identifiers.py --verify-sweep oldName [--except docs/discussions/<naming-review>.md]

Prints the replacement count per name, or the sweep's verdict; exits 1 on any violation.
"""

import argparse
import os
import re
import subprocess
import stat
import sys
import tempfile

ZIG_KEYWORDS = frozenset("""
addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime
const continue defer else enum errdefer error export extern fn for if inline noalias noinline
nosuspend opaque or orelse packed linksection pub resume return struct suspend switch test
threadlocal try union unreachable usingnamespace var volatile while
""".split())

IDENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def bounded(name):
    """Match the identifier `name` only when nothing identifier-like touches either side."""
    return re.compile(r"(?<![A-Za-z0-9_])" + re.escape(name) + r"(?![A-Za-z0-9_])")


def fail(msg):
    print("rename-identifiers: error: %s" % msg, file=sys.stderr)
    sys.exit(1)


def parse_map(entries, allow_merge):
    pairs = []
    for entry in entries:
        for item in entry.split(","):
            item = item.strip()
            if not item:
                continue
            if item.count("=") != 1:
                fail("map entry %r is not old=new" % item)
            old, new = (part.strip() for part in item.split("="))
            if not IDENT.fullmatch(old) or not IDENT.fullmatch(new):
                fail("map entry %r is not a pair of identifiers" % item)
            if old == new:
                fail("map entry %r renames a name to itself" % item)
            if new in ZIG_KEYWORDS:
                fail("new name %r is a Zig keyword" % new)
            pairs.append((old, new))
    if not pairs:
        fail("empty rename table")
    olds = [old for old, _ in pairs]
    news = [new for _, new in pairs]
    if len(set(olds)) != len(olds):
        fail("duplicate old name in the table")
    if len(set(news)) != len(news) and not allow_merge:
        fail("duplicate new name in the table (use --allow-merge to fold spellings together)")
    clash = sorted(set(olds) & set(news))
    if clash:
        fail("old/new sets overlap (chained rename): %s" % ", ".join(clash))
    return pairs


def declared(text, name):
    # `zfn` is this fork's declaration keyword and sits where `fn` does, so the same prefix
    # pattern recognizes both; a `zfn`-declared name is a declaration, not a call site.
    return re.search(r"(?m)^\s*(?:pub\s+)?(?:inline\s+|noinline\s+|extern\s+|export\s+)?(?:zfn|fn|const|var)\s+" + re.escape(name) + r"\b", text) is not None


def rewrite(text, name, replacement):
    return bounded(name).sub(replacement, text)


SENTINEL = "\x00"


def canonical(text, names):
    """Collapse every name to one sentinel, so two texts compare equal exactly when they differ
    only in those identifiers."""
    for name in sorted(names, key=len, reverse=True):
        text = rewrite(text, name, SENTINEL)
    return text


def parse_names(entries):
    """Parse the sweep's name list: identifiers only, deduplicated, order preserved."""
    names = []
    for entry in entries:
        for item in entry.split(","):
            item = item.strip()
            if not item:
                continue
            if not IDENT.fullmatch(item):
                fail("sweep name %r is not an identifier" % item)
            if item not in names:
                names.append(item)
    if not names:
        fail("empty sweep list")
    return names


def tracked_files():
    """Every path git knows about, relative to the repository root."""
    listing = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"], check=False, capture_output=True, text=True
    )
    if listing.returncode != 0:
        fail("not inside a git work tree, so a sweep has nothing to enumerate")
    root = listing.stdout.strip()
    listing = subprocess.run(
        ["git", "-C", root, "ls-files", "-z"], check=False, capture_output=True
    )
    if listing.returncode != 0:
        fail("git ls-files failed under %s" % root)
    names = listing.stdout.decode("utf-8", "surrogateescape").split("\0")
    return root, [name for name in names if name]


def verify_sweep(names, excepts, printed_limit=40):
    """Prove the names are gone from the repository, or report every place they are not."""
    root, files = tracked_files()
    scanned = 0
    hits = []
    for name in files:
        if any(name.startswith(prefix) for prefix in excepts):
            continue
        path = os.path.join(root, name)
        try:
            with open(path, "r", encoding="utf-8") as handle:
                text = handle.read()
        except (OSError, UnicodeDecodeError):
            # Binary or unreadable: it cannot hold an identifier reference we could fix.
            continue
        scanned += 1
        for old in names:
            for match in bounded(old).finditer(text):
                line = text.count("\n", 0, match.start()) + 1
                hits.append((name, line, old))
    if not hits:
        print("sweep: OK  %d file(s) scanned, no occurrence of: %s" % (scanned, ", ".join(names)))
        return
    for name, line, old in hits[:printed_limit]:
        print("%s:%d: %s" % (name, line, old))
    if len(hits) > printed_limit:
        print("... and %d more" % (len(hits) - printed_limit))
    print("sweep: FAIL  %d occurrence(s) of %s in %d file(s)"
          % (len(hits), ", ".join(names), len({hit[0] for hit in hits})))
    sys.exit(1)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file")
    parser.add_argument("--map", action="append", dest="entries",
                        help="old=new[,old=new...]; repeatable")
    parser.add_argument("--allow-undeclared", action="store_true",
                        help="skip the declaration check (call sites in other files)")
    parser.add_argument("--allow-merge", action="store_true",
                        help="fold several old spellings into one existing name; proves the rewrite by canonical form and occurrence accounting")
    parser.add_argument("--scope-lines", metavar="START:END",
                        help="rewrite only this inclusive 1-based line slice; prove the prefix and suffix untouched")
    parser.add_argument("--dry-run", action="store_true", help="report without writing")
    parser.add_argument("--verify-sweep", action="append", dest="sweep", metavar="OLD[,OLD...]",
                        help="check that the old names are gone from the repository")
    parser.add_argument("--except", action="append", dest="excepts", default=[], metavar="PREFIX",
                        help="path prefix the sweep may skip (repeatable)")
    args = parser.parse_args(argv)

    if args.sweep:
        if args.file or args.entries:
            fail("--verify-sweep is a standalone check; run it after the per-file renames")
        verify_sweep(parse_names(args.sweep), args.excepts)
        return 0
    if not args.file or not args.entries:
        fail("a rename needs --file and --map (or use --verify-sweep)")
    if args.excepts:
        fail("--except belongs to --verify-sweep")

    pairs = parse_map(args.entries, args.allow_merge)
    with open(args.file, "r", encoding="utf-8") as handle:
        original = handle.read()

    scope_start = 0
    scope_end = len(original)
    scope_label = ""
    if args.scope_lines:
        parts = args.scope_lines.split(":")
        if len(parts) != 2 or not all(part.isdigit() for part in parts):
            fail("--scope-lines expects START:END with 1-based line numbers")
        first, last = (int(part) for part in parts)
        lines = original.splitlines(keepends=True)
        if first < 1 or last < first or last > len(lines):
            fail("--scope-lines %s is outside the file's %d line(s)" % (args.scope_lines, len(lines)))
        scope_start = sum(len(line) for line in lines[: first - 1])
        scope_end = sum(len(line) for line in lines[:last])
        scope_label = " (lines %d-%d)" % (first, last)

    scoped_source = original[scope_start:scope_end]
    counts = {}
    for old, new in pairs:
        found = len(bounded(old).findall(scoped_source))
        if found == 0:
            fail("old name %r does not occur in %s%s" % (old, args.file, scope_label))
        if not args.allow_merge and len(bounded(new).findall(original)) != 0:
            fail("new name %r already occurs in %s" % (new, args.file))
        if not args.allow_undeclared and not declared(scoped_source, old):
            fail("old name %r is not declared in %s%s (use --allow-undeclared for call sites)"
                 % (old, args.file, scope_label))
        counts[old] = found

    # Longest first, so a name that prefixes another cannot consume the longer match.
    rewritten_source = scoped_source
    for old, new in sorted(pairs, key=lambda pair: -len(pair[0])):
        rewritten_source = rewrite(rewritten_source, old, new)
    rewritten = original[:scope_start] + rewritten_source + original[scope_end:]

    # Byte-level proof. Inside a scoped rename the proof runs on the slice, while the prefix and
    # suffix must stay byte-identical so a same-named binding outside the slice cannot be touched.
    if args.scope_lines:
        prefix = original[:scope_start]
        suffix = original[scope_end:]
        suffix_start = len(rewritten) - len(suffix)
        if rewritten[:scope_start] != prefix:
            fail("scoped rewrite changed the prefix")
        if rewritten[suffix_start:] != suffix:
            fail("scoped rewrite changed the suffix")

    if args.allow_merge:
        # The round trip cannot inverse a fold, so the proof is the canonical form plus a count:
        # equality after every old and new name collapses to one sentinel, no old name left, and
        # each target carrying exactly its previous occurrences plus the ones folded into it.
        names = {old for old, _ in pairs} | {new for _, new in pairs}
        if canonical(rewritten_source, names) != canonical(scoped_source, names):
            fail("rewrite changed bytes that are not table names (canonical form differs)")
        for old, _ in pairs:
            if bounded(old).search(rewritten_source):
                fail("old name %r survives the rewrite" % old)
        for new in sorted({new for _, new in pairs}):
            folded = sum(counts[old] for old, target in pairs if target == new)
            before = len(bounded(new).findall(scoped_source))
            after = len(bounded(new).findall(rewritten_source))
            if after != before + folded:
                fail("target %r has %d occurrence(s), expected %d" % (new, after, before + folded))
    else:
        # Mapping the new names back must reproduce the input exactly, and mapping the input
        # forward must reproduce the rewrite. Anything else on any line changed.
        def map_back(text):
            for old, new in pairs:
                text = rewrite(text, new, old)
            return text

        def map_forward(text):
            for old, new in pairs:
                text = rewrite(text, old, new)
            return text

        if args.scope_lines:
            if map_back(rewritten_source) != scoped_source:
                fail("scoped rewrite changed bytes that are not table names (mapping back differs)")
            if map_forward(scoped_source) != rewritten_source:
                fail("scoped rewrite is not the faithful forward mapping (mapping forward differs)")
        else:
            if map_back(rewritten) != original:
                fail("rewrite changed bytes that are not table names (mapping back differs)")
            if map_forward(original) != rewritten:
                fail("rewrite is not the faithful forward mapping (mapping forward differs)")

    for old, new in pairs:
        print("%-22s -> %-22s %d" % (old, new, counts[old]))
    print("%s: %d name(s), %d replacement(s)%s" % (
        args.file, len(pairs), sum(counts.values()), scope_label))
    if args.dry_run:
        print("dry run: not written")
        return 0

    directory = os.path.dirname(os.path.abspath(args.file))
    # mkstemp creates 0600, and os.replace keeps that: without carrying the original mode over, a
    # rename silently strips a script's execute bit and the next run fails with "Permission denied"
    # in a file the rename was not supposed to touch in any other way.
    mode = stat.S_IMODE(os.stat(args.file).st_mode)
    handle, tmp_path = tempfile.mkstemp(dir=directory, prefix=".rename-", suffix=".tmp")
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            out.write(rewritten)
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, args.file)
    except BaseException:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
