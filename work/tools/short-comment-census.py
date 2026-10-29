#!/usr/bin/env python3
"""Census and reader's preview of short comment blocks in a Zig source file.

The long comments in `z_lowering.zig` were read line by line (blocks of five or more lines). The short
ones never were, and they are the text most likely to have gone stale: a one-line rule sits next to
code that keeps changing, and no gate can tell whether it still describes it. This tool makes that
set enumerable so a reading pass has a boundary rather than a feeling.

A *block* is a maximal run of consecutive lines whose first non-space characters are `//` (or `///`)
-- same prefix, no blank line between. Trailing comments (`code // text`) are counted separately
because they make a different claim: they annotate the statement on their own line.

Usage:
    python3 work/tools/short-comment-census.py FILE                # histogram + totals
    python3 work/tools/short-comment-census.py FILE --list 1 4     # blocks of 1..4 lines, with text
    python3 work/tools/short-comment-census.py FILE --list 1 4 --from 1 --to 905
    python3 work/tools/short-comment-census.py FILE --stale-numbers # blocks whose text holds a number

Section attribution follows the file's `// ==== Title ====` banners, so a batch can be read one
region at a time and the progress recorded as "regions read" rather than "lines skimmed".
"""

import argparse
import re
import sys

BANNER = re.compile(r"^// ==== (.+) ====$")


def blocks(lines):
    """Yield (start, end, prefix, text_lines) for every maximal same-prefix comment run."""
    i = 0
    n = len(lines)
    while i < n:
        stripped = lines[i].lstrip()
        prefix = "///" if stripped.startswith("///") else ("//" if stripped.startswith("//") else None)
        if prefix is None:
            i += 1
            continue
        start = i
        texts = []
        while i < n:
            cur = lines[i]
            s = cur.lstrip()
            if s.startswith("///"):
                this = "///"
            elif s.startswith("//"):
                this = "//"
            else:
                break
            if this != prefix:
                break
            texts.append(s[len(this):].strip())
            i += 1
        yield start, i - 1, prefix, texts


def sections(lines):
    marks = [(i, m.group(1).strip()) for i, line in enumerate(lines) if (m := BANNER.match(line.strip()))]
    return marks


def region_of(marks, index):
    name = "prelude"
    for line_no, title in marks:
        if line_no <= index:
            name = title
        else:
            break
    return name


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--list", nargs=2, type=int, metavar=("MIN", "MAX"))
    ap.add_argument("--from", dest="first", type=int, default=1)
    ap.add_argument("--to", dest="last", type=int, default=0)
    ap.add_argument("--stale-numbers", action="store_true",
                    help="only listed blocks whose text contains a digit")
    args = ap.parse_args(argv)

    with open(args.file, encoding="utf-8") as f:
        lines = f.read().splitlines()
    marks = sections(lines)
    total = len(lines)
    last = args.last or total

    all_blocks = []
    trailing = 0
    for start, end, prefix, texts in blocks(lines):
        if not (args.first - 1 <= start < last):
            continue
        all_blocks.append((start + 1, end + 1, prefix, texts))
    for line in lines[args.first - 1:last]:
        if line.lstrip().startswith("//"):
            continue
        if "//" in line:
            trailing += 1

    sizes = {}
    for start, end, prefix, texts in all_blocks:
        sizes.setdefault(len(texts), [0, 0])
        sizes[len(texts)][0] += 1
        sizes[len(texts)][1] += len(texts)

    print(f"file: {args.file}  lines {args.first}-{last} of {total}")
    print(f"blocks: {len(all_blocks)}  comment lines: {sum(len(b[3]) for b in all_blocks)}"
          f"  trailing comments: {trailing}")
    print("size  blocks  lines")
    for size in sorted(sizes):
        print(f"{size:4d}  {sizes[size][0]:6d}  {sizes[size][1]:5d}")

    if not args.list:
        return 0
    lo, hi = args.list
    shown = 0
    shown_lines = 0
    for start, end, prefix, texts in all_blocks:
        if len(texts) == 1 and BANNER.match("// " + texts[0]):
            continue  # section banner: names a region, makes no claim
        if not (lo <= len(texts) <= hi):
            continue
        if args.stale_numbers and not any(ch.isdigit() for ch in " ".join(texts)):
            continue
        shown += 1
        shown_lines += len(texts)
        print(f"\n[{region_of(marks, start - 1)}]  {start}-{end}  ({len(texts)})")
        for text in texts:
            print(f"    {text}")
    print(f"\nshown: {shown} blocks / {shown_lines} lines")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
