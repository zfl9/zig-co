#!/usr/bin/env python3
"""Census of maintainability smells in `z_lower.zig`: size, arity, nesting, duplication.

`fn-census.py` answers "how big did each function get"; this tool answers "what will the next
reader trip over", so each section is a smell with a measurement behind it rather than an opinion.

Sections and what counts:
  size      own line count per function (nested declarations subtracted, as `fn-census.py` does)
  arity     top-level parameters per `fn` declaration; >= 8 is the line where a call site stops
            being readable, and every such function is reported
  nesting   maximum brace depth inside a function body; deep bodies hide their own control flow
  width     lines past the repository's practical limit (110 columns). Counted, not judged:
            `zig fmt` never folds comments or string literals, so a wide line is often a fact of
            the text rather than a formatting choice
  docs      `fn` declarations with no `///` immediately above; getters and one-line wrappers are
            expected here, so the tool prints them all and the reader separates the two
  boilerplate  repeated constructs that a helper could own: decline log sites, mutex pairs,
            internal assertions, escape hatches, TODO markers, non-ASCII text
  duplication  function pairs whose 4-gram token sets overlap (Jaccard >= threshold). Token
            grams catch structural copies that a line-set comparison misses when statements are
            reordered; a container and its method overlap by construction, which the tool says

Usage:
  python3 work/tools/zlower-smell-census.py                 # default: work/zig-src/src/z_lower.zig
  python3 work/tools/zlower-smell-census.py --top 20 --min-jaccard 0.45

The tool only reads. Numbers are meant to be quoted with the command that produced them, so a
later run can disagree and the disagreement is visible.
"""

from __future__ import annotations

import argparse
import collections
import importlib.util
import itertools
import pathlib
import re
import sys

DEFAULT_PATH = "work/zig-src/src/z_lower.zig"
DEFAULT_LIMIT = 110


def load_fn_census():
    """Reuse the masking and line helpers rather than keeping a second copy of them."""
    here = pathlib.Path(__file__).resolve().parent
    spec = importlib.util.spec_from_file_location("fn_census", here / "fn-census.py")
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


def find_matching(masked: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(masked)):
        if masked[i] == "{":
            depth += 1
        elif masked[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def find_paren(masked: str, open_idx: int) -> int:
    depth = 0
    for i in range(open_idx, len(masked)):
        if masked[i] == "(":
            depth += 1
        elif masked[i] == ")":
            depth -= 1
            if depth == 0:
                return i
    return -1


def functions(source: str, masked: str, line_of):
    """Every `fn` declaration with its parameter span and body span."""
    out = []
    for match in re.finditer(r"\bfn\s+([A-Za-z_][\w]*)\s*\(", masked):
        open_paren = match.end() - 1
        close_paren = find_paren(masked, open_paren)
        if close_paren < 0:
            continue
        body_open = masked.find("{", close_paren)
        if body_open < 0:
            continue
        body_close = find_matching(masked, body_open)
        if body_close < 0:
            continue
        out.append(
            {
                "name": match.group(1),
                "line": line_of(source, match.start()),
                "params": masked[open_paren + 1 : close_paren],
                "body": (body_open, body_close),
                "body_line": line_of(source, body_open),
                "end_line": line_of(source, body_close),
            }
        )
    return out


def count_params(params: str) -> int:
    inner = params.strip()
    if not inner:
        return 0
    depth = 0
    count = 1
    for ch in inner:
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif ch == "," and depth == 0:
            count += 1
    return count


def body_depth(masked: str, span) -> int:
    depth = 0
    deepest = 0
    for ch in masked[span[0] : span[1]]:
        if ch == "{":
            depth += 1
            deepest = max(deepest, depth)
        elif ch == "}":
            depth -= 1
    return deepest


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("path", nargs="?", default=DEFAULT_PATH)
    parser.add_argument("--top", type=int, default=12)
    parser.add_argument("--min-jaccard", type=float, default=0.40)
    parser.add_argument("--width", type=int, default=DEFAULT_LIMIT)
    args = parser.parse_args()

    fn_census = load_fn_census()
    source = pathlib.Path(args.path).read_text()
    masked = fn_census.mask(source)
    lines = source.splitlines()
    fns = functions(source, masked, fn_census.line_of)

    print(f"# {args.path}: {len(lines)} lines, {len(fns)} fn declarations")
    code = sum(1 for l in lines if l.strip() and not l.lstrip().startswith("//"))
    comment = sum(1 for l in lines if l.lstrip().startswith("//"))
    print(f"# code {code}, comment {comment} ({100 * comment // max(len(lines), 1)}%), blank {len(lines) - code - comment}")

    # size: own lines = body span minus the line spans of nested declarations. Nested spans can
    # nest further (a container method inside a factory), so the covered lines are merged before
    # subtracting -- counting declarations instead of lines would over-subtract.
    spans = sorted((f["body"][0], f["body"][1]) for f in fns)
    sized = []
    for f in fns:
        lo, hi = f["body"]
        covered = []
        for a, b in spans:
            if lo < a and b < hi:
                first = fn_census.line_of(source, a)
                last = fn_census.line_of(source, b)
                if covered and first <= covered[-1][1] + 1:
                    covered[-1][1] = max(covered[-1][1], last)
                else:
                    covered.append([first, last])
        nested_lines = sum(last - first + 1 for first, last in covered)
        own = fn_census.line_of(source, hi) - f["body_line"] + 1 - nested_lines
        # A comptime factory (`fn X(comptime T: type) type` returning `struct { ... }`) declares a
        # container rather than carrying logic of its own; say so instead of ranking it as a giant.
        head = masked[f["body"][0] : f["body"][1]]
        kind = "factory" if re.search(r"\breturn\s+struct\b", head) else "fn"
        sized.append((own, f["line"], f["name"], kind))
    sized.sort(reverse=True)
    big = [row for row in sized if row[0] >= 80]
    print(f"\n== size: {len(big)} declarations >= 80 own lines (of {len(fns)}) ==")
    for own, line, name, kind in big[: args.top]:
        print(f"  {own:>4}  L{line:<6} {name} ({kind})")

    # arity
    arity = sorted(((count_params(f["params"]), f["line"], f["name"]) for f in fns), reverse=True)
    wide = [row for row in arity if row[0] >= 8]
    print(f"\n== arity: {len(wide)} functions with >= 8 parameters; distribution {dict(sorted(collections.Counter(n for n, _, _ in arity).items()))} ==")
    for n, line, name in wide:
        print(f"  {n:>3} params  L{line:<6} {name}")

    # nesting
    depths = sorted(((body_depth(masked, f["body"]), f["line"], f["name"]) for f in fns), reverse=True)
    deep = [row for row in depths if row[0] >= 7]
    print(f"\n== nesting: {len(deep)} functions with brace depth >= 7 ==")
    for depth, line, name in deep[: args.top]:
        print(f"  depth {depth:<3} L{line:<6} {name}")

    # width
    wide_lines = [(i + 1, len(l)) for i, l in enumerate(lines) if len(l) > args.width]
    kinds = collections.Counter()
    for line_no, _ in wide_lines:
        text = lines[line_no - 1].lstrip()
        if text.startswith("//"):
            kinds["comment"] += 1
        elif '"' in lines[line_no - 1]:
            kinds["string"] += 1
        else:
            kinds["code"] += 1
    print(f"\n== width: {len(wide_lines)} lines > {args.width} columns {dict(kinds)} ==")
    for line_no, width in sorted(wide_lines, key=lambda row: -row[1])[: args.top]:
        print(f"  L{line_no:<6} width={width}")

    # docs
    undocumented = []
    for f in fns:
        above = lines[f["line"] - 2].lstrip() if f["line"] >= 2 else ""
        if not above.startswith("///"):
            undocumented.append((f["line"], f["name"]))
    print(f"\n== docs: {len(undocumented)} of {len(fns)} fn declarations have no /// above ==")
    for line, name in undocumented[: args.top]:
        print(f"  L{line:<6} {name}")

    # boilerplate
    patterns = {
        "decline log sites": r'log\.debug\("decline step=',
        "log.debug total": r"log\.debug\(",
        "mutex.lock": r"comp\.mutex\.lock\(\)",
        "mutex.unlock": r"comp\.mutex\.unlock\(\)",
        "ice(": r"\bice\(",
        "gateFail(": r"gateFail\(",
        "unreachable": r"\bunreachable\b",
        "std.debug.assert": r"std\.debug\.assert",
        "orelse {": r"orelse\s*\{",
        "TODO/FIXME/HACK": r"\b(TODO|FIXME|HACK|XXX)\b",
        "non-ASCII": r"[^\x00-\x7f]",
    }
    print("\n== boilerplate ==")
    for label, pattern in patterns.items():
        print(f"  {label:<20} {len(re.findall(pattern, source))}")

    # duplication
    grams = []
    for f in fns:
        body = masked[f["body"][0] : f["body"][1]]
        if len(body.strip().splitlines()) < 12:
            continue
        toks = re.findall(r"[A-Za-z_]\w*|\.\w+|[{}()\[\];,.:=<>!&|+\-*/%@]", body)
        grams.append((f["name"], f["line"], set(tuple(toks[i : i + 4]) for i in range(len(toks) - 3))))
    pairs = []
    for (n1, l1, g1), (n2, l2, g2) in itertools.combinations(grams, 2):
        if not g1 or not g2:
            continue
        jaccard = len(g1 & g2) / len(g1 | g2)
        if jaccard >= args.min_jaccard:
            pairs.append((jaccard, n1, l1, n2, l2))
    pairs.sort(reverse=True)
    print(f"\n== duplication: {len(pairs)} function pairs with 4-gram Jaccard >= {args.min_jaccard} ==")
    for jaccard, n1, l1, n2, l2 in pairs[: args.top]:
        print(f"  {jaccard:.2f}  {n1}(L{l1})  <->  {n2}(L{l2})")
    print("  (a container and its own method overlap by construction: the method's body is a subset)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
