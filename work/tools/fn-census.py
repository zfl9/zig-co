#!/usr/bin/env python3
"""Function-size census for a Zig source file.

Usage:
    python3 work/tools/fn-census.py FILE [--top N] [--tsv]

Prints one row per function: name, first line, last line, total lines, "own" lines (total minus
the declarations nested inside it), how many functions are nested, the brace depth of the
declaration (0 = top level, 1 = method of a container), and the section banner it falls under.
`--top N` prints the N largest by own lines instead of the TSV, which is what a "which functions
are too big" question wants.

Reliability rests on masking: string literals, character literals, line comments and `\\\\`
multiline-string content are replaced by spaces with newlines preserved, so matching braces over
the masked text cannot be fooled by a `{` inside a message string. `body_open` additionally skips
a return type group introduced by a type keyword (`error{...}`), because the first `{` after a
signature is otherwise the error set, not the body.

What this measures is shape, not dead statements: Zig rejects unused locals and parameters, so an
accepted function has no dead locals. Dead *declarations* are the other tool's job
(`dead-decl-scan.py`); note that its documented limit -- declarations inside a container are
invisible to it -- is why a census like this one is also how `Survey.isLive` was found: a private
method nothing calls, at 100% of the file's line count, invisible to every existing check.
"""

import argparse
import re

ID = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def mask(src: str) -> str:
    """Blank out comments and literals, preserving every newline."""
    out = list(src)
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == "\n":
            i += 1
            continue
        if c == "/" and i + 1 < n and src[i + 1] == "/":
            while i < n and src[i] != "\n":
                out[i] = " "
                i += 1
            continue
        if c == '"':
            i += 1
            while i < n:
                if src[i] == "\\" and i + 1 < n:
                    out[i] = " "
                    out[i + 1] = " "
                    i += 2
                    continue
                if src[i] == '"':
                    i += 1
                    break
                if src[i] != "\n":
                    out[i] = " "
                i += 1
            continue
        if c == "'":
            i += 1
            while i < n:
                if src[i] == "\\" and i + 1 < n:
                    out[i] = " "
                    out[i + 1] = " "
                    i += 2
                    continue
                if src[i] == "'":
                    i += 1
                    break
                if src[i] != "\n":
                    out[i] = " "
                i += 1
            continue
        if c == "\\" and i + 1 < n and src[i + 1] == "\\":
            while i < n and src[i] != "\n":
                out[i] = " "
                i += 1
            continue
        i += 1
    return "".join(out)


def find_matching(masked: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(masked)):
        if masked[i] == "{":
            depth += 1
        elif masked[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return len(masked) - 1


def body_open(masked: str, start: int) -> int:
    """Index of the body brace, skipping an `error{...}`/`struct{...}` return type group."""
    depth = 0
    i = start
    while i < len(masked):
        c = masked[i]
        if c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
        elif c == ";" and depth == 0:
            return -1
        elif c == "{" and depth == 0:
            prev = masked[max(0, i - 12) : i]
            if re.search(r"\b(error|struct|union|enum|opaque)\s*$", prev):
                i = find_matching(masked, i) + 1
                continue
            return i
        i += 1
    return -1


def line_of(src: str, idx: int) -> int:
    return src.count("\n", 0, idx) + 1


def census(path: str):
    src = open(path, encoding="utf-8").read()
    masked = mask(src)
    banners = [(line_of(src, m.start()), m.group(1)) for m in re.finditer(r"^// ==== (.+) ====$", src, re.M)]

    def banner_at(line: int) -> str:
        name = "-"
        for banner_line, text in banners:
            if banner_line <= line:
                name = text
            else:
                break
        return name

    # Brace depth at each index, to label a declaration with its container depth.
    depth = 0
    depths = []
    for c in masked:
        depths.append(depth)
        if c == "{":
            depth += 1
        elif c == "}":
            depth = max(0, depth - 1)

    rows = []
    for m in re.finditer(r"\bfn\s+(" + ID.pattern + r")\s*\(", masked):
        name = m.group(1)
        open_idx = body_open(masked, m.end() - 1)
        if open_idx < 0:
            continue
        close_idx = find_matching(masked, open_idx)
        first = line_of(src, m.start())
        last = line_of(src, close_idx)
        rows.append(
            {
                "name": name,
                "first": first,
                "last": last,
                "lines": last - first + 1,
                "depth": depths[m.start()],
                "part": banner_at(first),
            }
        )
    rows.sort(key=lambda r: r["first"])
    for r in rows:
        nested = [o for o in rows if o is not r and o["first"] > r["first"] and o["last"] <= r["last"]]
        r["nested"] = len(nested)
        r["own"] = r["lines"] - sum(o["lines"] for o in nested)
    return rows


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("file")
    ap.add_argument("--top", type=int, default=0, help="print the N largest by own lines")
    ap.add_argument("--tsv", action="store_true", help="print the full table as TSV")
    ap.add_argument("--section", default="", help="restrict --tsv to one section banner name")
    args = ap.parse_args()

    rows = census(args.file)
    if args.top:
        for r in sorted(rows, key=lambda r: -r["own"])[: args.top]:
            nested = f" (+{r['lines'] - r['own']} nested)" if r["nested"] else ""
            print(f"{r['own']:5d}{nested:16s} {r['first']:5d}-{r['last']:<5d} {r['name']}")
        return
    print("name\tfirst\tlast\tlines\town\tnested\tdepth\tsection")
    for r in sorted(rows, key=lambda r: -r["own"]):
        if args.section and r["part"] != args.section:
            continue
        print(
            f"{r['name']}\t{r['first']}\t{r['last']}\t{r['lines']}\t{r['own']}\t"
            f"{r['nested']}\t{r['depth']}\t{r['part']}"
        )


if __name__ == "__main__":
    main()
