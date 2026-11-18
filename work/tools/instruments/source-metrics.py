#!/usr/bin/env python3
"""Report each function's size, and name the shapes a large body's size comes from.

A length alone is the cheapest reading and the easiest to misread: a 350-line body can be a tag
catalog the compiler's own union forces, or five copies of one pass written out five times. The two
read identically in `wc -l` and call for opposite responses, so this tool answers with the number and
with the shape behind it -- how many of the body's lines carry no code, how many are `switch` labels,
whether it repeats one callee, how deep its loops nest -- and leaves the verdict to the reader. An
instrument reports; it never fails because a body is long.

Every part of that shape is exact rather than estimated. Function extents, switch arms and loop
nesting come from the AST bridge in `work/tools/source-ast/`, the one sanctioned answer to a
structural question about Zig source (`docs/conventions.md` section 2.2): a length guessed from
indentation or from a brace count reads `{` inside a string literal and reports a plausible wrong
window. The comment/blank split comes from `lib/strip_comments.py`, whose subject is text, and whose
byte-length preservation is what lets a line number be taken once and reused.

What each column means, and what it deliberately cannot see:

  * `own` is a function's body lines with the functions written inside it subtracted. Without that
    subtraction a generic type factory -- `OperandWalker` here, whose body is a struct full of
    methods -- is billed for all of them at once and tops every list for being a container. A line
    shared by a nested declaration and its parent's code counts once, in the parent.
  * `code` is the own lines holding code; the rest are comment-only or blank, and are printed
    separately because prose is not the cost this tool measures. A body that is long because it
    explains itself reads very differently from one that is long because it accumulates.
  * `labels` is the run from each `switch` arm's first label to its `=>`, read off the case's span
    and its target span, so comments written between labels count as what they are -- part of the
    run that says which tags this body handles. A long body whose lines are mostly labels is a
    catalog of the tags the code covers, not tangled logic, and the column exists so the difference
    is visible instead of having to be guessed from the length.
  * `nest` is control nesting: how many enclosing branch bodies a construct sits in. Every `if`,
    `while`, `for` and `switch` is one level, and an `else if` chain costs a level per link, because
    the chained `if` is a statement inside the outer one's `else`. The branches come from the index's
    own spans, so a level is a statement a reader sees, never an indentation step: a call's argument
    list or a struct literal that happens to line up two levels deep is not counted, and a one-line
    `if (a) if (b) run();` is. The one boundary left is scope rather than shape: a `comptime` block
    at container scope belongs to no function, so it has no row to be measured in.
  * the repeat count in a long body's evidence counts call facts by the callee's own token, so
    `a.get(...)` and `b.get(...)` count together: the number answers "how often does this body do
    the same thing", not "to which receiver". A grouping paren or an `if` condition is a `call` fact
    to the bridge's token walk with no callee span; those are skipped, because they cannot repeat a
    name and would otherwise inflate every count in the file. It annotates a long body instead of
    raising a finding of its own: `toRef` thirteen times is an idiom and `alwaysAssert` thirteen
    times is thirteen invariants, and only a body worth reading twice makes the difference matter.

The exit code is reserved for "cannot answer": the bridge refused, or the index contradicted itself
in a way this tool checks (a body outside its function, a nested body outside its parent, a parent
chain that does not terminate, negative own lines). Finding a long body is a reading, not a failure.

Usage:
    python3 work/tools/instruments/source-metrics.py [FILE...] [--top N] [--max-code-lines N]
        [--max-nesting N] [--min-repeats N]

FILE defaults to the lowering pass source set (`src/z_lowering.zig` plus `src/z_lowering/*.zig`).
Several files are measured in one
invocation, which is also one bridge run. `--top 0` prints the distributions and the findings with
no function table.
"""

from __future__ import annotations

import argparse
import statistics
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any

sys.dont_write_bytecode = True

TOOL_ROOT = Path(__file__).resolve().parent
sys.path.insert(0, str(TOOL_ROOT.parent / "lib"))
sys.path.insert(0, str(TOOL_ROOT.parent / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT, anchor  # noqa: E402 (sibling helper, located by its own marker)
import zig_source_ast_client as source_ast  # noqa: E402
from strip_comments import strip_comments  # noqa: E402

DEFAULT_FILES = tuple(
    str(path.relative_to(REPO_ROOT)) for path in lowering_sources.pass_paths()
)
# Five levels of control nesting is where a body stops reading as a sequence and starts reading as
# a state machine that has to be held in the head. Three would flag a table pass (a loop over
# instructions, a switch over tags, an `if` per operand), which is ordinary code.
MAX_NESTING = 5
# Own-line buckets. The point of the histogram is a distribution, not one maximum.
BUCKETS = ((1, 10), (11, 20), (21, 50), (51, 100), (101, 200), (201, 400))
# How many repeated callees one finding may name before the evidence turns into a list.
REPORTED_CALLEES = 3


@dataclass
class Body:
    """One function's measured extent, in the currencies a reader needs to judge it."""

    name: str
    start_line: int
    own_lines: int
    code_lines: int
    label_lines: int
    arms: int
    nesting: int
    calls: int
    callees: tuple[tuple[str, int], ...]
    nested: int


@dataclass
class FileMetrics:
    """One source file: its bodies, and the file-level totals the bodies divide up."""

    path: Path
    file_lines: int
    bodies: list[Body]

    @property
    def body_lines(self) -> int:
        """Return the non-overlapping body lines: every function counted once, nesting included."""
        return sum(body.own_lines for body in self.bodies)

    @property
    def code_lines(self) -> int:
        """Return the lines inside those bodies that hold code."""
        return sum(body.code_lines for body in self.bodies)


def span_lines(src: source_ast.SourceText, span: dict[str, int]) -> int:
    """Return how many source lines a span covers.

    The span is half-open in bytes, so the last byte that belongs to it is `end - 1`. Taking `end`
    instead would bill a body for the line its closing brace shares with whatever follows, which in
    a file of adjacent declarations is the next function's `///` comment.
    """
    last = span["end"] - 1 if span["end"] > span["start"] else span["start"]
    return src.line_of(last) - src.line_of(span["start"]) + 1


def holds(outer: dict[str, int], inner: dict[str, int]) -> bool:
    """Return whether `inner` lies inside `outer`."""
    return outer["start"] <= inner["start"] and inner["end"] <= outer["end"]


def check_index(path: Path, record: dict[str, Any]) -> None:
    """Refuse an index whose spans contradict each other, before any number is reported.

    Every reading below is a difference of spans, so a broken relation does not fail -- it produces
    a plausible number. A function's body outside its own declaration, or a nested function outside
    the body that claims it, means the numbers describe nothing; saying so is the only honest
    answer, and it is the one reading this tool must not derive.
    """
    functions = {function["id"]: function for function in record["functions"]}
    for function in record["functions"]:
        if not holds(function["span"], function["body_span"]):
            raise source_ast.SourceAstError(
                f"{path}: body of {function['name']} lies outside its declaration"
            )
        parent_id = function.get("parent")
        if parent_id is None:
            continue
        parent = functions.get(parent_id)
        if parent is None:
            raise source_ast.SourceAstError(
                f"{path}: {function['name']} names parent {parent_id!r}, which the record lacks"
            )
        if not holds(parent["body_span"], function["body_span"]):
            raise source_ast.SourceAstError(
                f"{path}: {function['name']} lies outside the body of its parent {parent['name']}"
            )
        seen: set[int] = set()
        walk: dict[str, Any] | None = function
        while walk is not None and walk.get("parent") is not None:
            if walk["id"] in seen:
                raise source_ast.SourceAstError(
                    f"{path}: the parent chain of {function['name']} does not terminate"
                )
            seen.add(walk["id"])
            walk = functions.get(walk["parent"])


def qualified_name(record: dict[str, Any], function: dict[str, Any]) -> str:
    """Return the name a reader would search for: `Container.outer.inner`.

    A function's owner is the innermost container holding it, which the index does not spell out;
    its `parent` is the enclosing function instead. Both are published, so the path is assembled
    from ids and spans rather than from the name's shape -- this file declares `deinit` eighteen
    times and `init` four, and only the container tells them apart.
    """
    functions = {candidate["id"]: candidate for candidate in record["functions"]}
    parts = [function["name"]]
    parent_id = function.get("parent")
    for _ in range(len(functions)):
        if parent_id is None:
            break
        parent = functions[parent_id]
        parts.append(parent["name"])
        parent_id = parent.get("parent")
    container = source_ast.innermost_container(record, function["span"])
    if container is not None:
        parts.append(source_ast.container_path(record, container))
    return ".".join(reversed(parts))


def own_value(total: int, path: Path, name: str, what: str, nested: int) -> int:
    """Subtract what nested functions already account for, and refuse a negative remainder."""
    remaining = total - nested
    if remaining < 0:
        raise source_ast.SourceAstError(
            f"{path}: {name} claims {total} {what} inside its body while its nested functions "
            f"claim {nested}: the spans overlap"
        )
    return remaining


def code_lines_in(src: source_ast.SourceText, blanked: list[str], span: dict[str, int]) -> int:
    """Count the span's lines that still hold code once comments and literals are blanked."""
    last = span["end"] - 1 if span["end"] > span["start"] else span["start"]
    first = src.line_of(span["start"]) - 1
    return sum(1 for index in range(first, src.line_of(last)) if blanked[index].strip())


def switch_metrics(
    src: source_ast.SourceText, record: dict[str, Any]
) -> tuple[dict[int, int], dict[int, int]]:
    """Return each function's label lines and `switch` arms.

    The index attributes a switch to the innermost function holding it, so no span search is needed
    here. A case's label run is the gap between its first label and the target its `=>` introduces:
    the lines a body spends saying which tags it handles. A comment written inside that run is
    counted with it, because that is where a label group explains itself.
    """
    labels: dict[int, int] = {}
    arms: dict[int, int] = {}
    for switch in record["switches"]:
        owner = switch.get("function")
        if owner is None:
            continue
        arms[owner] = arms.get(owner, 0) + len(switch["cases"])
        for case in switch["cases"]:
            labels[owner] = labels.get(owner, 0) + (
                src.line_of(case["target_span"]["start"]) - src.line_of(case["span"]["start"]) + 1
            )
    return labels, arms


def control_metrics(record: dict[str, Any]) -> dict[int, list[dict[str, int]]]:
    """Return each function's control constructs as `(span, branches)` pairs.

    A construct is one `if`, `while`, `for` or `switch`, and its branches are the spans a nested
    construct can sit inside: every `else`, an `if`'s `then` body, a loop's repeating body, and a
    switch arm's target. The clauses count here rather than only the repeating parts: a loop's
    `else` runs after the last iteration and an `else if` link lives inside the previous link's
    `else`, so a construct written in either is one level deeper than the statement that holds it.
    Nesting is the count of branches around a construct, so the pair is what a consumer needs and
    the depth stays a containment question rather than a stored number.

    Constructs at container scope -- inside a `comptime` block -- are attributed to no function by
    the index and are skipped: this tool reports per function, and a construct outside every one has
    no row to land in.
    """
    constructs: dict[int, list[dict[str, int]]] = {}

    def add(owner: int | None, span: dict[str, int], branches: list[dict[str, int]]) -> None:
        if owner is None:
            return
        constructs.setdefault(owner, []).append({"span": span, "branches": branches})

    for conditional in record["conditionals"]:
        branches = [conditional["body_span"]]
        if conditional["else_span"]["end"] > conditional["else_span"]["start"]:
            branches.append(conditional["else_span"])
        add(conditional.get("function"), conditional["span"], branches)
    for loop in record["loops"]:
        branches = [loop["body_span"]]
        if loop["else_span"]["end"] > loop["else_span"]["start"]:
            branches.append(loop["else_span"])
        add(loop.get("function"), loop["span"], branches)
    for switch in record["switches"]:
        add(switch.get("function"), switch["span"], [case["target_span"] for case in switch["cases"]])
    return constructs


def control_nesting(constructs: list[dict[str, int]]) -> int:
    """Return how deep one of a function's constructs nests inside the others' branches."""
    depth = 0
    for construct in constructs:
        enclosing = sum(
            1
            for other in constructs
            if other is not construct
            and any(holds(branch, construct["span"]) for branch in other["branches"])
        )
        depth = max(depth, 1 + enclosing)
    return depth


def innermost_body(functions: dict[int, dict[str, Any]], span: dict[str, int]) -> int | None:
    """Return the id of the innermost function body holding a span, or None at file scope."""
    best: int | None = None
    best_size = 0
    for ident, function in functions.items():
        body = function["body_span"]
        if not holds(body, span):
            continue
        size = body["end"] - body["start"]
        if best is None or size < best_size:
            best, best_size = ident, size
    return best


def call_metrics(
    src: source_ast.SourceText,
    record: dict[str, Any],
    functions: dict[int, dict[str, Any]],
) -> tuple[dict[int, int], dict[int, dict[str, int]]]:
    """Return each function's call count and callee tallies.

    Calls are the one fact the index publishes without an owner, so the owner is the innermost body
    holding the call's span. A paren with no callee token -- a grouping, an `if` or `while`
    condition -- is a `call` fact to the bridge's token walk; those are dropped, since they can
    neither repeat a name nor belong to a receiver.
    """
    calls: dict[int, int] = {}
    callees: dict[int, dict[str, int]] = {}
    for fact in record["token_facts"]:
        if fact["kind"] != "call" or fact["name"]["end"] <= fact["name"]["start"]:
            continue
        owner = innermost_body(functions, fact["span"])
        if owner is None:
            continue
        calls[owner] = calls.get(owner, 0) + 1
        table = callees.setdefault(owner, {})
        name = src.slice(fact["name"])
        table[name] = table.get(name, 0) + 1
    return calls, callees


def measure(path: Path, record: dict[str, Any]) -> FileMetrics:
    """Measure one indexed file."""
    check_index(path, record)
    src = source_ast.SourceText(path, record)
    blanked = strip_comments(src.text).splitlines()
    file_lines = src.text.count("\n") + (0 if src.text.endswith("\n") else 1)

    functions = {function["id"]: function for function in record["functions"]}
    children: dict[int, list[dict[str, Any]]] = {ident: [] for ident in functions}
    for function in record["functions"]:
        parent_id = function.get("parent")
        if parent_id is not None:
            children[parent_id].append(function)

    labels, arms = switch_metrics(src, record)
    constructs = control_metrics(record)
    calls, callees = call_metrics(src, record, functions)

    bodies: list[Body] = []
    for function in record["functions"]:
        ident = function["id"]
        nested = children[ident]
        own_lines = own_value(
            span_lines(src, function["body_span"]),
            path,
            function["name"],
            "lines",
            sum(span_lines(src, child["body_span"]) for child in nested),
        )
        code_lines = own_value(
            code_lines_in(src, blanked, function["body_span"]),
            path,
            function["name"],
            "code lines",
            sum(code_lines_in(src, blanked, child["body_span"]) for child in nested),
        )
        bodies.append(
            Body(
                name=qualified_name(record, function),
                start_line=src.line_of(function["span"]["start"]),
                own_lines=own_lines,
                code_lines=code_lines,
                label_lines=labels.get(ident, 0),
                arms=arms.get(ident, 0),
                nesting=control_nesting(constructs.get(ident, [])),
                calls=calls.get(ident, 0),
                callees=tuple(
                    sorted(callees.get(ident, {}).items(), key=lambda item: (-item[1], item[0]))
                ),
                nested=len(nested),
            )
        )

    bodies.sort(key=lambda body: (-body.own_lines, body.start_line))
    return FileMetrics(path=path, file_lines=file_lines, bodies=bodies)


def percentile(values: list[int], fraction: float) -> int:
    """Return the value at `fraction` of the sorted list, without interpolating."""
    if not values:
        return 0
    ordered = sorted(values)
    return ordered[min(len(ordered) - 1, int(fraction * len(ordered)))]


def display_path(path: Path) -> Path:
    """Return the path as a reader types it: repository-relative whenever it is inside the tree."""
    return path.relative_to(REPO_ROOT) if path.is_relative_to(REPO_ROOT) else path


def print_file(
    metrics: FileMetrics, top: int, max_code_lines: int, max_nesting: int, min_repeats: int
) -> None:
    """Print one file's distributions, function table and findings."""
    counts = [body.own_lines for body in metrics.bodies]
    share = 100 * metrics.body_lines // max(metrics.file_lines, 1)
    prose = metrics.body_lines - metrics.code_lines
    nested = sum(body.nested for body in metrics.bodies)
    shown = display_path(metrics.path)
    print(f"== {shown} ==")
    print(
        f"  functions {len(metrics.bodies)} ({nested} written inside another), "
        f"file lines {metrics.file_lines}"
    )
    print(
        f"  body lines {metrics.body_lines} ({share}% of the file, each function counted once), "
        f"code {metrics.code_lines}, comment or blank {prose}"
    )
    if counts:
        print(
            f"  own lines: median {statistics.median(counts):.0f}"
            f"  p75 {percentile(counts, 0.75)}  p90 {percentile(counts, 0.90)}"
            f"  p95 {percentile(counts, 0.95)}  p99 {percentile(counts, 0.99)}"
            f"  max {max(counts)}"
        )
    else:
        print("  own lines: no function in this file")
    print("  own-line buckets")
    for low, high in BUCKETS:
        selected = [count for count in counts if low <= count <= high]
        print(f"    {low:4d}-{high:<4d} {len(selected):4d} functions  {sum(selected):6d} lines")
    beyond = [count for count in counts if count > BUCKETS[-1][1]]
    if beyond:
        print(
            f"    {BUCKETS[-1][1] + 1:4d}+     {len(beyond):4d} functions  {sum(beyond):6d} lines"
        )

    if top:
        print("\n  longest functions (own lines; nested functions excluded)")
        print(
            f"    {'own':>5} {'code':>5} {'label':>5} {'arms':>4} {'nest':>5}"
            f"  {'line':>7}  function"
        )
        for body in metrics.bodies[:top]:
            print(
                f"    {body.own_lines:5d} {body.code_lines:5d} {body.label_lines:5d} "
                f"{body.arms:4d} {body.nesting:5d}  {body.start_line:7d}  {body.name}"
            )

    findings: list[tuple[str, Body, str]] = []
    for body in metrics.bodies:
        if body.code_lines > max_code_lines:
            repeated = [item for item in body.callees if item[1] >= min_repeats]
            said = ""
            if repeated:
                said = "; " + ", ".join(
                    f"{name} x{count}" for name, count in repeated[:REPORTED_CALLEES]
                ) + f" of {body.calls} calls"
            findings.append(
                (
                    "long-body",
                    body,
                    f"code {body.code_lines} > {max_code_lines} "
                    f"(own {body.own_lines}, labels {body.label_lines}, arms {body.arms}{said})",
                )
            )
        if body.nesting >= max_nesting:
            findings.append(("deep-nesting", body, f"control nesting {body.nesting}"))

    print(
        f"\n  findings (long-body > {max_code_lines} code lines, "
        f"deep-nesting >= {max_nesting} deep, repeats >= {min_repeats} calls)"
    )
    if not findings:
        print("    none")
    for rule, body, evidence in sorted(findings, key=lambda item: (-item[1].own_lines, item[0])):
        print(f"    {shown}:{body.start_line}  {rule:12s} {body.name:34s} {evidence}")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(
        description="Report Zig function sizes and the shapes their length comes from.",
    )
    parser.add_argument(
        "files",
        nargs="*",
        help=f"source files to measure (default: {' '.join(DEFAULT_FILES)})",
    )
    parser.add_argument("--top", type=int, default=25, help="function rows per file (0 hides them)")
    parser.add_argument(
        "--max-code-lines",
        type=int,
        default=80,
        help="code lines above which a body is reported as long (default: 80)",
    )
    parser.add_argument(
        "--max-nesting",
        type=int,
        default=MAX_NESTING,
        help=f"control nesting above which a body is reported as deep (default: {MAX_NESTING})",
    )
    parser.add_argument(
        "--min-repeats",
        type=int,
        default=4,
        help="occurrences of one callee that count as repetition (default: 4)",
    )
    options = parser.parse_args(argv)
    if (
        options.top < 0
        or options.max_code_lines < 1
        or options.min_repeats < 2
        or options.max_nesting < 1
    ):
        parser.error("--top needs >= 0, --max-code-lines and --max-nesting >= 1, --min-repeats >= 2")

    paths = [anchor(name) for name in (options.files or DEFAULT_FILES)]
    try:
        records = source_ast.load_files(paths)
        for index, path in enumerate(paths):
            if index:
                print()
            metrics = measure(path, records[str(path)])
            print_file(
                metrics,
                options.top,
                options.max_code_lines,
                options.max_nesting,
                options.min_repeats,
            )
    except source_ast.SourceAstError as error:
        sys.exit(f"source-metrics: {error}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
