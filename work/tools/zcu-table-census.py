#!/usr/bin/env python3
"""Census the writers, readers and lock discipline of the z tables `Zcu` owns.

Every z table carries its publication story in a doc comment: who writes it, who reads it, and
which lock covers it. Those stories are prose, so a table can gain a writer -- or lose its lock --
without the comment following it, and the mismatch surfaces much later as a race or as a reader
that trusts a value nobody publishes. This tool lists the access points mechanically so the prose
can be checked against the code rather than trusted.

The field set is read from `Zcu.zig` itself (every `z_*` declaration), not from a list kept here: a
new table joins the census the moment it is declared, which is also the moment its prose is
certainly missing.

Two readings are deliberately permissive. `getPtr` counts as a write only when the lines right
after it assign through the pointer, because one call site copies the entry out and another
re-points it. Lock coverage is a net depth measured from the enclosing function's first line, with
`defer ... unlock()` counted as still held at the access: the pass hands the mutex over and back by
hand across re-entrant waits, so a fixed window around an access would read those reads as
unlocked.

What the census cannot decide is whether a missing lock is a bug: a table documented as
single-threaded is meant to be read unlocked. It reports the access points; the doc comment next to
the declaration is what says which of them is allowed to be bare.

Usage:
    python3 work/tools/zcu-table-census.py [--src work/zig-src/src] [--tsv]
"""
import argparse
import collections
import re
import sys
from pathlib import Path

FIELD_DECL = re.compile(r"^\s*(z_[a-z_]+):\s")
FUNC_HEAD = re.compile(r"(?:pub )?fn \w+")
ACCESS = r"\bzcu\.{0}\b|\bself\.{0}\b"


def fields_of(src: Path) -> list[str]:
    """Read the z state a `Zcu` carries, in declaration order."""
    names = []
    for line in (src / "Zcu.zig").read_text().splitlines():
        match = FIELD_DECL.match(line)
        if match:
            names.append(match.group(1))
    return names


def access_of(fields: list[str], text: str) -> str | None:
    if text.strip().startswith(("//", "///")):
        return None
    for field in fields:
        if re.search(ACCESS.format(field), text):
            return field
    return None


def kind_of(line: str, field: str, following: str) -> str:
    if re.search(r"\.%s\.(put|putNoClobber|getOrPut|fetchPut|putAssumeCapacity)\(" % field, line):
        return "write"
    if re.search(r"\.%s\.(swapRemove|remove|clearRetainingCapacity|clearAndFree)\(" % field, line):
        return "erase"
    if re.search(r"\.%s\.deinit\(" % field, line):
        return "deinit"
    if re.search(r"\.%s\.getPtr\(" % field, line):
        return "write" if re.search(r"entry\.\* =|entry\.\w+ =", following) else "read"
    if re.search(r"\.%s\s*=([^=]|$)" % field, line):
        return "write"
    return "read"


def enclosing_fn_start(lines: list[str], index: int) -> int:
    for back in range(index, -1, -1):
        if FUNC_HEAD.match(lines[back]):
            return back
    return 0


def holds_lock(lines: list[str], index: int) -> bool:
    """Net lock depth from the enclosing function's first line to the access.

    A `defer ... unlock()` releases when the function returns, so it is still held at the access and
    is not subtracted; a hand-written `unlock()` before a re-entrant wait is.
    """
    depth = 0
    for line in lines[enclosing_fn_start(lines, index) : index + 1]:
        if re.search(r"comp\.mutex\.lock\(\)", line):
            depth += 1
        elif "defer" not in line and re.search(r"comp\.mutex\.unlock\(\)", line):
            depth -= 1
    return depth > 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--src", default="work/zig-src/src", type=Path)
    parser.add_argument("--tsv", action="store_true", help="one row per access point, tab separated")
    args = parser.parse_args()

    fields = fields_of(args.src)
    if not fields:
        print("no z_* declaration found in %s/Zcu.zig" % args.src, file=sys.stderr)
        return 1

    rows: dict[str, list[tuple[str, str, bool]]] = collections.defaultdict(list)
    for path in sorted(args.src.rglob("*.zig")):
        lines = path.read_text().splitlines()
        for index, line in enumerate(lines):
            field = access_of(fields, line)
            if field is None:
                continue
            kind = kind_of(line, field, "\n".join(lines[index : index + 6]))
            if kind == "deinit":
                continue
            location = "%s:%d" % (path.relative_to(args.src), index + 1)
            rows[field].append((kind, location, holds_lock(lines, index)))

    if args.tsv:
        for field in fields:
            for kind, location, locked in sorted(rows[field]):
                print("%s\t%s\t%s\t%s" % (field, kind, "lock" if locked else "unlocked", location))
        return 0

    print("%-26s %3s %3s %3s  %s" % ("field", "w", "e", "r", "unlocked access points"))
    for field in fields:
        counts = collections.Counter(kind for kind, _, _ in rows[field])
        unlocked = [loc for _, loc, locked in rows[field] if not locked]
        print(
            "%-26s %3d %3d %3d  %s"
            % (field, counts["write"], counts["erase"], counts["read"], " ".join(sorted(unlocked)))
        )
    for field in fields:
        print("\n### %s" % field)
        for kind, location, locked in sorted(rows[field]):
            print("  %-5s %-8s %s" % (kind, "lock" if locked else "unlocked", location))
    return 0


if __name__ == "__main__":
    sys.exit(main())
