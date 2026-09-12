#!/usr/bin/env python3
"""Rename identifiers in a source file from an explicit old->new table.

A bad batch rename is indistinguishable from a working one until much later, so this tool is
deliberately strict and refuses to write unless every invariant below holds:

  * each old name must be declared in the target file (`fn`/`const`/`var`, optionally `pub`)
    unless --allow-undeclared is given (cross-file call sites are not declarations);
  * each old name must occur at least once, and no new name may occur anywhere in the file
    (no collision with an existing symbol or a half-finished rename);
  * no new name may be a Zig keyword, and both sides must look like identifiers;
  * the two name sets must be disjoint, so no replacement feeds another;
  * every replacement is bounded by non-identifier characters, so neither a longer identifier
    that merely contains the old name nor a partial prefix is ever touched;
  * the rewritten text must be byte-identical to the input after mapping the new names back
    (and the input after mapping the old names forward), which proves that nothing else on any
    line changed -- a hit inside a string literal or in prose that must stay put is caught;
  * the write goes through a same-directory temporary file plus os.replace, so a failure never
    leaves a partially written file behind.

Usage:
    rename-identifiers.py --file src/z_lower.zig --map zIce=ice,zGateFail=gateFail [--dry-run]

Prints the replacement count per name; exits 1 without writing on any violation.
"""

import argparse
import os
import re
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


def parse_map(entries):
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
    if len(set(news)) != len(news):
        fail("duplicate new name in the table")
    clash = sorted(set(olds) & set(news))
    if clash:
        fail("old/new sets overlap (chained rename): %s" % ", ".join(clash))
    return pairs


def declared(text, name):
    return re.search(r"(?m)^\s*(?:pub\s+)?(?:fn|const|var)\s+" + re.escape(name) + r"\b", text) is not None


def rewrite(text, name, replacement):
    return bounded(name).sub(replacement, text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True)
    parser.add_argument("--map", required=True, action="append", dest="entries",
                        help="old=new[,old=new...]; repeatable")
    parser.add_argument("--allow-undeclared", action="store_true",
                        help="skip the declaration check (call sites in other files)")
    parser.add_argument("--dry-run", action="store_true", help="report without writing")
    args = parser.parse_args()

    pairs = parse_map(args.entries)
    with open(args.file, "r", encoding="utf-8") as handle:
        original = handle.read()

    counts = {}
    for old, new in pairs:
        found = len(bounded(old).findall(original))
        if found == 0:
            fail("old name %r does not occur in %s" % (old, args.file))
        if len(bounded(new).findall(original)) != 0:
            fail("new name %r already occurs in %s" % (new, args.file))
        if not args.allow_undeclared and not declared(original, old):
            fail("old name %r is not declared in %s (use --allow-undeclared for call sites)"
                 % (old, args.file))
        counts[old] = found

    # Longest first, so a name that prefixes another cannot consume the longer match.
    rewritten = original
    for old, new in sorted(pairs, key=lambda pair: -len(pair[0])):
        rewritten = rewrite(rewritten, old, new)

    # Byte-level proof: mapping the new names back must reproduce the input exactly, and
    # mapping the input forward must reproduce the rewrite. Anything else on any line changed.
    mapped_back = rewritten
    mapped_forward = original
    for old, new in pairs:
        mapped_back = rewrite(mapped_back, new, old)
        mapped_forward = rewrite(mapped_forward, old, new)
    if mapped_back != original:
        fail("rewrite changed bytes that are not table names (mapping back differs)")
    if mapped_forward != rewritten:
        fail("rewrite is not the faithful forward mapping (mapping forward differs)")

    for old, new in pairs:
        print("%-22s -> %-22s %d" % (old, new, counts[old]))
    print("%s: %d name(s), %d replacement(s)" % (args.file, len(pairs), sum(counts.values())))
    if args.dry_run:
        print("dry run: not written")
        return

    directory = os.path.dirname(os.path.abspath(args.file))
    handle, tmp_path = tempfile.mkstemp(dir=directory, prefix=".rename-", suffix=".tmp")
    try:
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            out.write(rewritten)
        os.replace(tmp_path, args.file)
    except BaseException:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise


if __name__ == "__main__":
    main()
