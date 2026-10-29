#!/usr/bin/env python3
"""Census of maintainability smells in `z_lowering.zig`: size, arity, nesting, duplication.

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
  small copies  the same measure restricted to bodies of 4-11 lines, which the section above
            filters out. A five-line lookup written twice is invisible to the 12-line floor and
            invisible to a reader, because neither copy looks worth abstracting
  orphan docs  a field carrying a doc block of 10+ lines with no blank `///` in it. A field doc
            is one to three lines; ten unbroken lines on `body` means the docs of several fields
            were left behind when those fields moved, and they now describe nothing. Raising the
            floor past 10 keeps whole-paragraph field docs (`unreported_ref`) out of the report
  abbreviations  how often a short spelling and its full form both appear (`opt_` vs `optional_`,
            `idx` vs `index`). Both sides being common is the finding; one side being universal
            is not

Usage:
  python3 work/tools/z-lowering-smell-census.py                 # default: work/zig-src/src/z_lowering.zig
  python3 work/tools/z-lowering-smell-census.py --top 20 --min-jaccard 0.45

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

DEFAULT_PATH = "work/zig-src/src/z_lowering.zig"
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

    # Small copies: the section above drops anything under 12 lines, which is exactly where a
    # duplicated lookup hides -- neither copy is long enough to look worth abstracting.
    small = []
    for f in fns:
        body = masked[f["body"][0] : f["body"][1]]
        count = len(body.strip().splitlines())
        if not 4 <= count <= 11:
            continue
        toks = re.findall(r"[A-Za-z_]\w*|\.\w+|[{}()\[\];,.:=<>!&|+\-*/%@]", body)
        small.append((f["name"], f["line"], set(tuple(toks[i : i + 4]) for i in range(len(toks) - 3))))
    narrow = []
    for (n1, l1, g1), (n2, l2, g2) in itertools.combinations(small, 2):
        if not g1 or not g2:
            continue
        jaccard = len(g1 & g2) / len(g1 | g2)
        if jaccard >= 0.8:
            narrow.append((jaccard, n1, l1, n2, l2))
    narrow.sort(reverse=True)
    print(f"\n== small copies: {len(narrow)} pairs of 4-11 line bodies with 4-gram Jaccard >= 0.80 ==")
    for jaccard, n1, l1, n2, l2 in narrow[: args.top]:
        print(f"  {jaccard:.2f}  {n1}(L{l1})  <->  {n2}(L{l2})")
    if len(narrow) >= 8:
        print("  (a file that forwards one AIR instruction or ZIR tag per arm shares those arms'")
        print("   shape by construction: `airAnd` and `airOr` differ in the opcode, not in the body)")

    # Orphan docs: a field doc that runs long without a blank `///` means several sections were
    # glued together when the fields they described moved away.
    field_line = re.compile(r"^\s{4}[a-z_]\w*\s*:\s*\S")
    orphans = []
    i = 0
    while i < len(lines):
        if lines[i].lstrip().startswith("///"):
            start = i
            while i < len(lines) and lines[i].lstrip().startswith("///"):
                i += 1
            block = lines[start:i]
            blank = sum(1 for b in block if b.strip() == "///")
            target = lines[i] if i < len(lines) else ""
            if len(block) >= 10 and blank == 0 and field_line.match(target):
                orphans.append((len(block), start + 1, target.strip()))
        else:
            i += 1
    print(f"\n== orphan docs: {len(orphans)} field docs of 10+ unbroken lines ==")
    for length, line_no, target in orphans:
        print(f"  {length:>3} lines  L{line_no:<6} -> {target[:64]}")

    # Abbreviations: both spellings in common use is the finding; a lone spelling is a convention.
    prose_free = re.sub(r'"(?:[^"\\]|\\.)*"', " ", re.sub(r"//[^\n]*", " ", source))
    idents = collections.Counter(re.findall(r"[A-Za-z_]\w*", prose_free))

    def spelled(stem: str) -> int:
        # Whole identifiers, underscore-separated parts, and camelCase prefixes only. A stem that
        # merely ends a word is not evidence: `Capacity` ends in `ty` and says nothing about how
        # this file abbreviates `type`. Missing a camelCase suffix (`resultTy`) is the cheaper
        # error than counting every `-ity` noun in the file.
        pattern = re.compile(
            r"^(?:%s$|%s_|.*_%s(?:_|$)|%s(?=[A-Z]))" % (stem, stem, stem, stem)
        )
        return sum(n for word, n in idents.items() if pattern.search(word))

    pairs = [
        ("opt", "optional"), ("idx", "index"), ("ty", "type"), ("ptr", "pointer"),
        ("len", "length"), ("ref", "reference"), ("arg", "argument"), ("val", "value"),
        ("cnt", "count"), ("buf", "buffer"), ("pos", "position"), ("num", "number"),
    ]
    both = []
    for short, long in pairs:
        a, b = spelled(short), spelled(long)
        if min(a, b) >= 3:
            both.append((min(a, b), short, a, long, b))
    both.sort(reverse=True)
    print(f"\n== abbreviations: {len(both)} stems spelled both ways at least 3 times each ==")
    for _, short, a, long, b in both:
        print(f"  {short:<8}{a:>5}   {long:<10}{b:>5}")
        # Counts alone mislead: `type` is mostly InternPool constant names (`u32_type`), which is an
        # upstream convention rather than this file spelling `ty` two ways. The names are the fact.
        for stem in (short, long):
            pattern = re.compile(
                r"^(?:%s$|%s_|.*_%s(?:_|$)|%s(?=[A-Z]))" % (stem, stem, stem, stem)
            )
            hits = sorted(((n, w) for w, n in idents.items() if pattern.search(w)), reverse=True)[:4]
            print(f"    {stem:<9} " + ", ".join(f"{w} ({n})" for n, w in hits))
    print("  (a lone spelling is a convention -- `inst`/`len`/`ref` have no long form in this file)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
