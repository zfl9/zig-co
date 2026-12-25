#!/usr/bin/env python3
"""Normalize Zig layout: blank lines, top-level tests, and a literal's type.

The source index supplies every declaration's span, so the tool never guesses a scope from
indentation or counts braces. It makes three independent layout decisions:

  * a leading `//!` module doc is separated from the first entity (declaration or root field) by
    one blank line; a `///` block directly above that entity is its own documentation and keeps its
    place, while any other comment in the gap is an error rather than prose this tool may move or
    absorb;
  * the import block is dense: `@import` declarations and every name aliased from them, directly or
    through zero or more `.` accesses, sit on adjacent lines, with one blank line separating the
    block from the first declaration. The seeds are the index's `is_import` fact, not a text scan:
    an import inside a function body or a `test` block is a local binding, not a block member;

  * every pair of top-level declarations has exactly one blank line between them, including the
    declaration's directly attached `///` or `//` comment block;
  * a declaration after the file root's field block is separated from that block;
  * a container's self-reference (`const T = @This();`) is separated from its field block by one
    blank line, so the alias reads as the container's header; the file root also follows the order
    import/alias block, then `@This()` and its field block when present, then other declarations,
    and declarations between the alias and the field block are reported for manual reordering;
  * inside a container, functions get the same one-line separation from their preceding field,
    member or function, while field groups stay dense; a returned anonymous struct counts as a
    container for the methods written directly in it;
  * a function-local container sequence (the named types inside a returned anonymous struct) gets
    the same one-line separation, and a local `const`/`var` directly before the `return struct`
    that holds it gets one blank line;
  * top-level `test` blocks move to the end of the file as one trailing group, in source order,
    with their attached comments;
  * a struct or array literal carries no type of its own: `var storage: Storage = .{};` rather
    than `var storage = Storage{};`. The type moves into the declaration's annotation, and a
    literal that already has an annotation drops its redundant copy.

`--order MANIFEST` is a separate mode: it moves the named top-level declarations into the
manifest's order using the index's exact spans, leaving imports, the root `@This()` reference and
its fields as a fixed prefix and tests as a fixed suffix. It does not sort by kind or name; the
manifest is the only statement of the intended order. Every declaration between the prefix and the
tests must appear exactly once, so adding a declaration makes the next run fail until the manifest
is updated. `--order-dump PATH` writes that manifest in the file's current order; edit the lines,
then run `--order`. A missing or extra selector is an error, never a silent placement.

Only whitespace-only gaps (optionally ending in the field comma or container semicolon that ends
the preceding declaration) are rewritten. A gap holding a free-standing comment is left alone and
reported, because deleting prose is not a layout decision.

The literal rule is not cosmetic. `T{...}` builds a complete value and stores it, while `.{...}`
initializes the declaration's storage field by field, so the two spellings differ in what a field
initializer may read of the destination and in how many stores a packed struct's fields cost. The
anonymous form is the one the language documents for a value whose type the declaration states.
The rule declines the rewrites that would not be the same program: an inferred array length, a
type declared in place, a type that disagrees with the annotation, and a type carrying a comment.

The tool is a dry run unless `--apply` is passed. Before writing it re-indexes the rewritten bytes
and proves that a second planning pass finds nothing to do, so a write that would not be idempotent
fails instead of landing. `--check` is the gate form of that dry run: it reports every pending
rewrite and exits 1 without writing, so drift cannot land while nobody remembers to re-run the
tool. `--apply` and `--check` are exclusive.

`--unused-decls` switches the tool to detection: it reports every file-scope `const`, `var`, `fn`
or import that no reachable code references, and exits 1 when it finds one. Zig has no package
privacy, so a private declaration is reachable only from its own file and one rule covers an unused
helper and an unused import alike. A declaration named only from another dead declaration is dead
too, so the check iterates to a fixed point instead of counting occurrences naively. Detection does
not rewrite; `--apply` is ignored in this mode.

Usage:
    python3 work/tidy-zig-layout.py [--root DIR] [--apply] [--check] [--tests-to-end]
        [--blank-lines] [--literal-types] [--verbose] [--unused-decls] [--literal-check]
    python3 work/tidy-zig-layout.py --root FILE --order-dump PATH
    python3 work/tidy-zig-layout.py --order MANIFEST [--apply]

`--literal-check` switches the literal rule to detection, the way `--unused-decls` does for
declarations: it reports the declarations still spelled with a typed literal and exits 1. It reports
only the rewrites the apply mode would perform, never the ones it declines for a stated reason.
`work/gates.sh` runs it as the `literal-types` gate, so the spelling stays enforced instead of
resting on whoever remembers to run the rewriter; `source-layout` runs `--check` the same way for
the blank-line and test-order rules. It also enforces the root layout order: the import/alias
block first, then a `@This()` self-reference and its field block when present, then the remaining
declarations; files without the self-reference have no self-reference/field segment. Order
violations (including a declaration between the alias and its fields) are reported, never
reordered: moving a declaration is a manual ordering decision.

Exit status is 0 on a successful dry run, apply or check, 1 when a detection mode finds something,
2 on an index or layout error.
"""

from __future__ import annotations

import argparse
import bisect
import os
import pathlib
import re
import sys
import tempfile
from dataclasses import dataclass
from typing import Any

sys.dont_write_bytecode = True

TOOL_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOL_DIR / "lib"))
sys.path.insert(0, str(TOOL_DIR / "source-ast"))

from lowering_sources import FACADE, pass_paths  # noqa: E402 (the pass's own file set)
from repo import REPO_ROOT, anchor  # noqa: E402 (sibling helper, located by its own marker)
from strip_comments import strip_comments  # noqa: E402 (the one blanker of prose)
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    containers_for_span_ownership,
    fields_for_container,
    initializers,
    innermost_container,
    load_file,
    load_files,
    members_for_container,
)

# The declaration kinds that bind a name at file scope, and so have a spelling a human can grep.
# `test` and `comptime` are excluded by having no usable name rather than by being harmless.
DECLARATION_KINDS = ("const", "var", "fn", "zfn")
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


@dataclass(frozen=True)
class Declaration:
    """One top-level declaration with the comment block that belongs to it."""

    fact: dict[str, Any]
    start: int
    end: int
    trivia_start: int
    kind: str
    is_import: bool

    @property
    def name(self) -> str:
        name = self.fact.get("name")
        return name if isinstance(name, str) else "<anonymous>"


@dataclass(frozen=True)
class Edit:
    """One whitespace rewrite: replace `[start, end)` with `replacement`."""

    start: int
    end: int
    replacement: bytes
    description: str
    line: int


@dataclass(frozen=True)
class RootDeclaration:
    """One named declaration at file scope.

    Every file-scope `const`, `var`, and `fn` is here, not only imports: Zig's module privacy is
    per-file, so a private declaration nothing in its own file names is invisible to the compiler
    and to every functional test, which is the same surplus an unused import is.
    """

    declaration: Declaration
    name: str
    is_import: bool


@dataclass(frozen=True)
class LayoutOrderFinding:
    """One declaration or field violating the root/container layout order."""

    line: int
    message: str


@dataclass
class FilePlan:
    path: pathlib.Path
    original: bytes
    rewritten: bytes
    moved_tests: list[Declaration]
    edits: list[Edit]

    @property
    def changed(self) -> bool:
        return self.rewritten != self.original


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=None,
        help=(
            "file or directory to lay out (default: the whole lowering pass, the facade"
            " `src/z_lowering.zig` plus every file in its directory)"
        ),
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="write the rewritten files (default: report the plan only)",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="report pending layout rewrites and layout-shape violations and exit 1 without writing",
    )
    parser.add_argument(
        "--tests-to-end",
        action="store_true",
        help="move top-level test blocks to the end of the file",
    )
    parser.add_argument(
        "--blank-lines",
        action="store_true",
        help="normalize blank lines between declarations",
    )
    parser.add_argument(
        "--literal-types",
        action="store_true",
        help=(
            "prefer the anonymous literal: move a literal's type into the declaration's"
            " annotation and drop it from the initializer"
        ),
    )
    parser.add_argument(
        "--order",
        type=pathlib.Path,
        default=None,
        help="reorder one file from a manifest written by --order-dump",
    )
    parser.add_argument(
        "--order-dump",
        type=pathlib.Path,
        default=None,
        metavar="PATH",
        help="write the current declaration order of --root FILE as an order manifest",
    )
    parser.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="list every moved test block, whitespace edit, or unused declaration",
    )
    parser.add_argument(
        "--unused-decls",
        action="store_true",
        help="report file-scope declarations no reachable code references",
    )
    parser.add_argument(
        "--literal-check",
        action="store_true",
        help="report declarations a typed literal still spells the long way, and exit 1",
    )
    return parser.parse_args(argv)


def source_paths(root: pathlib.Path | None) -> list[pathlib.Path]:
    """Return the files to lay out: the whole pass by default, else one file or one directory.

    The default is `pass_paths`, which is the one definition of the pass's file set and what
    `pub-visibility`, `test-registration` and the import boundary all read. Globbing the internal
    directory instead would leave the facade -- which declares the entry points and the test block
    -- outside every layout, unused-declaration and literal check this tool performs.

    An explicit path keeps its own meaning: a file is that file, and a directory keeps its glob,
    because teeth cases point `--root` at a scratch tree that has no facade.
    """
    if root is None:
        return [path.resolve() for path in pass_paths(FACADE)]
    root = root.resolve()
    if root.is_file():
        return [root]
    if not root.is_dir():
        raise SourceAstError(f"layout: {root} is neither a file nor a directory")
    paths = sorted(root.glob("*.zig"))
    if not paths:
        raise SourceAstError(f"layout: no *.zig files under {root}")
    return paths


def line_offsets(raw: bytes) -> list[int]:
    """Return the byte offset of each line start, including one past a trailing newline."""
    offsets = [0]
    for index, byte in enumerate(raw):
        if byte == 0x0A:
            offsets.append(index + 1)
    return offsets


def line_start_of(starts: list[int], offset: int) -> int:
    """Return the byte offset of the line start that holds `offset`."""
    index = bisect.bisect_right(starts, offset) - 1
    return starts[index] if index >= 0 else starts[0]


def introducing_return_start(
    record: dict[str, Any], function_id: int | None, child_span: dict[str, int]
) -> int | None:
    """Return the start of the `return` this function's container rule should measure from.

    The literal being formatted is the anonymous container a factory *returns*; the index does not
    publish it, so the rule keys on the named containers the factory's body declares. Those reach it
    two ways, and the answer differs for each.

    A factory declares its inputs before the literal (`const Slot = struct { ... };` then
    `return struct { ... };`), so those children sit outside the expression and the statement is the
    first `return` after the last of them. A returned literal that also declares containers inline
    (`return struct { const VisitContext = ...; };`) has its children *inside* the expression, so
    containment names the statement directly and the "after the last child" rule finds nothing.

    Both arms filter by the owning function, and that check carries the weight: a factory may
    declare a helper whose body holds containers and its own `return`, both inside the factory's
    body span, so a text scan upwards or a nearest-return-by-position search measures the helper's
    statement. A bare `return;` is excluded because it introduces no container.
    """
    returns = [
        statement
        for statement in record["return_statements"]
        if statement.get("function") == function_id
        and statement["expr_span"]["start"] != statement["expr_span"]["end"]
    ]
    containing = [
        statement
        for statement in returns
        if statement["expr_span"]["start"] <= child_span["start"]
        and child_span["end"] <= statement["expr_span"]["end"]
    ]
    if containing:
        best = min(
            containing,
            key=lambda statement: statement["expr_span"]["end"] - statement["expr_span"]["start"],
        )
        return best["span"]["start"]
    following = [
        statement["span"]["start"]
        for statement in returns
        if statement["span"]["start"] > child_span["end"]
    ]
    return min(following, default=None)


def attached_comment_start(raw: bytes, declaration_start: int) -> int:
    """Return the first byte of the comment block written directly above a declaration.

    Only a contiguous block is attached. A blank line between a comment and the declaration makes
    the comment free-standing prose that a blank-line rule must not move or absorb, and the file's
    `//!` header is a boundary rather than a declaration's documentation.
    """
    starts = line_offsets(raw)
    line = bisect.bisect_right(starts, declaration_start) - 1
    if line < 0:
        raise SourceAstError(f"layout: declaration offset {declaration_start} is outside the file")
    earliest = starts[line]
    index = line - 1
    while index >= 0:
        end = starts[index + 1] if index + 1 < len(starts) else len(raw)
        current = raw[starts[index] : end]
        stripped = current.strip()
        if not stripped:
            break
        if not stripped.startswith(b"//"):
            break
        if stripped.startswith(b"//!"):
            break
        earliest = starts[index]
        index -= 1
    return earliest


def declarations(record: dict[str, Any], raw: bytes) -> list[Declaration]:
    """Return the top-level declarations in source order, with attached comment starts."""
    items = []
    for fact in record["root_declarations"]:
        span = fact["span"]
        start, end = span["start"], span["end"]
        if not 0 <= start <= end <= len(raw):
            raise SourceAstError(f"layout: root declaration span {span} is outside the file")
        trivia_start = attached_comment_start(raw, start)
        items.append(
            Declaration(
                fact=fact,
                start=start,
                end=end,
                trivia_start=trivia_start,
                kind=fact["kind"],
                is_import=bool(fact["is_import"]),
            )
        )
    items.sort(key=lambda item: item.start)
    for previous, current in zip(items, items[1:]):
        if current.trivia_start < previous.end:
            raise SourceAstError(
                f"layout: {previous.name} and {current.name} claim overlapping source ranges"
            )
    return items


def gap_replacement(gap: bytes, blank_lines: int) -> bytes | None:
    """Return the whitespace replacement for a gap, or None when it holds prose.

    A container field's comma and a nested container's semicolon sit outside the span the index
    publishes, so they ride with the gap. Preserving exactly that one punctuation byte lets the
    rule insert a blank line after a field without ever deleting the comma itself.
    """
    stripped = gap.strip(b" \t\r\n")
    if stripped == b"":
        return b"\n" * blank_lines
    if stripped in (b",", b";"):
        return stripped + b"\n" * blank_lines
    return None


def apply_edits(raw: bytes, edits: list[Edit]) -> bytes:
    """Apply non-overlapping edits, last first so earlier offsets stay valid."""
    ordered = sorted(edits, key=lambda edit: edit.start)
    for previous, current in zip(ordered, ordered[1:]):
        if current.start < previous.end:
            raise SourceAstError("layout: two rewrites overlap")
    result = bytearray(raw)
    for edit in reversed(ordered):
        result[edit.start : edit.end] = edit.replacement
    return bytes(result)


def move_tests_to_end(
    raw: bytes, declarations_list: list[Declaration]
) -> tuple[bytes, list[Declaration]]:
    """Move every test before the trailing test group to that group's start (or EOF)."""
    last_non_test = max(
        (index for index, item in enumerate(declarations_list) if item.kind != "test"),
        default=-1,
    )
    if last_non_test < 0:
        return raw, []
    moving = [item for item in declarations_list[: last_non_test + 1] if item.kind == "test"]
    if not moving:
        return raw, []

    blocks = []
    ranges = []
    for item in moving:
        start = item.trivia_start
        end = item.end
        if raw[end : end + 2] == b"\r\n":
            end += 2
        elif raw[end : end + 1] == b"\n":
            end += 1
        if start >= end:
            raise SourceAstError(f"layout: empty test block {item.name}")
        blocks.append(raw[start:end])
        ranges.append((start, end))
    for previous, current in zip(ranges, ranges[1:]):
        if current[0] < previous[1]:
            raise SourceAstError("layout: two test blocks overlap")

    kept = bytearray()
    cursor = 0
    for start, end in ranges:
        kept += raw[cursor:start]
        cursor = end
    kept += raw[cursor:]
    kept_bytes = bytes(kept)

    trailing = [
        item for item in declarations_list[last_non_test + 1 :] if item.kind == "test"
    ]
    if trailing:
        insert_original = trailing[0].trivia_start
        removed_before = sum(end - start for start, end in ranges if start < insert_original)
        insert_at = insert_original - removed_before
    else:
        insert_at = len(kept_bytes)

    moved_bytes = b"".join(
        block if block.endswith(b"\n") else block + b"\n" for block in blocks
    )
    before = kept_bytes[:insert_at]
    after = kept_bytes[insert_at:]
    if before and not before.endswith(b"\n"):
        moved_bytes = b"\n" + moved_bytes
    if after and not moved_bytes.endswith(b"\n"):
        moved_bytes += b"\n"
    return before + moved_bytes + after, moving


# A name derived from an import-block name: `const alias = std;` (zero dots) as well as
# `const child = std.mem;`, `const deep = std.debug.assert;`. The root must already be in the block,
# so `holder.field` joins only when `holder` is itself an import or an alias reached from one.
DERIVED_ALIAS = re.compile(rb"^(?:pub\s+)?const\s+([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)(?:\.\w+)*\s*;?$")
SELF_REF = re.compile(rb"^(?:pub\s+)?const\s+[A-Za-z_][A-Za-z0-9_]*\s*=\s*@This\(\)\s*;?$")

ORDER_SELECTOR = re.compile(r"^(decl|anon):(.+)$")


def declaration_end(raw: bytes, item: Declaration) -> int:
    """Return the byte after a declaration, including the `;` a container leaves outside its span."""
    end = item.end
    if raw[end : end + 1] == b";":
        end += 1
    return end


def order_selector_name(item: Declaration) -> str:
    """Return the manifest spelling for one declaration."""
    if item.name == "<anonymous>":
        return f"anon:{item.kind}"
    return f"decl:{item.name}"


def parse_order_manifest(path: pathlib.Path) -> tuple[pathlib.Path, list[str]]:
    """Read the target path and the ordered selectors from one manifest."""
    lines = []
    for number, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        lines.append((number, line))
    if not lines:
        raise SourceAstError(f"order: empty manifest {path}")
    target = anchor(lines[0][1])
    selectors = [line for _number, line in lines[1:]]
    if not selectors:
        raise SourceAstError(f"order: {path} names no declarations")
    return target, selectors


def resolve_order_selector(
    declarations_list: list[Declaration], selector: str, manifest: pathlib.Path
) -> Declaration:
    """Resolve one `decl:Name` / `anon:kind` / `decl:@offset` selector exactly once."""
    match = ORDER_SELECTOR.match(selector)
    if match is None:
        raise SourceAstError(
            f"order: {manifest}: bad selector {selector!r}; expected decl:Name or anon:kind"
        )
    kind, token = match.groups()
    if token.startswith("@"):
        try:
            offset = int(token[1:])
        except ValueError as error:
            raise SourceAstError(f"order: {manifest}: bad offset in {selector!r}") from error
        matches = [item for item in declarations_list if item.start == offset]
    elif kind == "anon":
        matches = [item for item in declarations_list if item.kind == token]
    else:
        matches = [item for item in declarations_list if item.name == token]
    if len(matches) != 1:
        raise SourceAstError(
            f"order: {manifest}: selector {selector!r} matches {len(matches)} declaration(s)"
        )
    item = matches[0]
    if item.kind == "test":
        raise SourceAstError(
            f"order: {manifest}: {selector!r} is a test; tests stay in their trailing group"
        )
    return item


def root_prefix_end(raw: bytes, record: dict[str, Any], declarations_list: list[Declaration]) -> int:
    """Return the byte after the fixed root prefix: imports, the `@This()` alias and its fields."""
    end = 0
    for item in declarations_list:
        if item.is_import:
            end = max(end, declaration_end(raw, item))
        elif SELF_REF.match(raw[item.start : item.end]):
            end = max(end, declaration_end(raw, item))
    for field in record.get("root_fields", ()):
        end = max(end, field["span"]["end"])
    return end


def order_dump(args: argparse.Namespace) -> int:
    if args.root is None or not args.root.resolve().is_file():
        raise SourceAstError("order: --order-dump needs --root pointing at one .zig file")
    path = args.root.resolve()
    raw = path.read_bytes()
    record = load_file(str(path))
    declarations_list = declarations(record, raw)
    prefix_end = root_prefix_end(raw, record, declarations_list)
    selectors = [
        order_selector_name(item)
        for item in declarations_list
        if item.kind != "test" and item.start >= prefix_end
    ]
    relative = display_path(path)
    lines = [
        "# tidy-zig-layout order manifest.",
        "# Edit the selectors below into the intended order, then run:",
        f"#   python3 work/tidy-zig-layout.py --order {display_path(args.order_dump)} --apply",
        f"# tests are kept in their trailing group; imports and the root @This() prefix are fixed.",
        relative,
        "",
        *selectors,
        "",
    ]
    text = "\n".join(lines)
    if str(args.order_dump) == "-":
        sys.stdout.write(text)
    else:
        args.order_dump.write_text(text, encoding="utf-8")
        print(f"order: wrote {len(selectors)} selector(s) to {display_path(args.order_dump)}")
    return 0


def order_apply(args: argparse.Namespace) -> int:
    target, selectors = parse_order_manifest(args.order)
    raw = target.read_bytes()
    record = load_file(str(target))
    declarations_list = declarations(record, raw)
    selected = [
        resolve_order_selector(declarations_list, selector, args.order)
        for selector in selectors
    ]
    if len({id(item) for item in selected}) != len(selected):
        raise SourceAstError(f"order: {args.order} selects a declaration more than once")
    prefix_end = selected[0].trivia_start
    tests = [item for item in declarations_list if item.kind == "test"]
    if tests:
        suffix_start = min(item.trivia_start for item in tests)
        if any(item.kind != "test" and item.start >= suffix_start for item in declarations_list):
            raise SourceAstError(
                "order: a declaration follows the trailing test group; move tests to the end first"
            )
    else:
        suffix_start = len(raw)
    selected_ids = {id(item) for item in selected}
    for item in declarations_list:
        if item.kind == "test":
            continue
        if item.start < prefix_end:
            if id(item) in selected_ids:
                raise SourceAstError(f"order: {item.name} is before the manifest's first selector")
            continue
        if item.start >= suffix_start:
            raise SourceAstError(f"order: {item.name} is after the trailing test group")
        if id(item) not in selected_ids:
            raise SourceAstError(
                f"order: {display_path(target)}: no selector for {order_selector_name(item)}"
            )
    if any(declaration_end(raw, item) > suffix_start for item in selected):
        raise SourceAstError("order: a selected declaration crosses the trailing test group")

    spans = [(prefix_end, prefix_end)]
    spans.extend(sorted((item.trivia_start, declaration_end(raw, item)) for item in selected))
    spans.append((suffix_start, suffix_start))
    for (left_start, left_end), (right_start, _right_end) in zip(spans, spans[1:]):
        gap = raw[left_end:right_start]
        if gap.strip(b" \t\r\n"):
            raise SourceAstError(
                f"order: {display_path(target)}: a gap holds prose not attached to a declaration"
            )

    blocks = [raw[item.trivia_start : declaration_end(raw, item)].rstrip(b"\n") for item in selected]
    chunks = [raw[:prefix_end].rstrip(b"\n"), *blocks, raw[suffix_start:].lstrip(b"\n").rstrip(b"\n")]
    rewritten = b"\n\n".join(chunk for chunk in chunks if chunk) + b"\n"
    print(
        f"order: {display_path(target)}: {len(selected)} declaration(s), "
        f"{len(raw)} -> {len(rewritten)} bytes"
    )
    if args.verbose:
        for item in selected:
            print(f"  {order_selector_name(item)}")
    if not args.apply:
        print("order: dry run; pass --apply to write")
        return 0
    write_file(target, rewritten)
    print("order: written")
    return 0


def import_block_names(raw: bytes, declarations_list: list[Declaration]) -> set[str]:
    """Return the names in the import block, closed under aliasing and dot access.

    The index's `is_import` seeds the set: that fact says the declaration's initializer roots at
    `@import`, and a text scan cannot answer it -- `fn helper() void { const local = @import("x.zig"); }`
    and `test { _ = @import("x.zig"); }` both spell the marker inside a body, and neither is an
    import binding. From those names, both a plain
    alias (`const io = std;`) and a dotted child (`const mem = std.mem;`) join the block; each new
    name can seed further aliases, so the walk runs to a fixed point. A dotted path rooted outside
    the block is just a value, not an import, and stays out of it.
    """
    names = {item.name for item in declarations_list if item.is_import}
    while True:
        added = False
        for item in declarations_list:
            if item.name in names:
                continue
            match = DERIVED_ALIAS.match(raw[item.start : item.end])
            if match is None or match.group(2).decode() not in names:
                continue
            names.add(item.name)
            added = True
        if not added:
            return names


def import_like(declaration: Declaration, import_names: set[str]) -> bool:
    """Whether a declaration belongs to the import block, which the caller has closed."""
    return declaration.name in import_names


def module_doc_end(raw: bytes) -> int | None:
    """Return the start of the first line after a leading `//!` block, or None without one.

    Only the contiguous header at byte zero counts: `attached_comment_start` stops here too, so a
    module doc is never absorbed into the first declaration's comment block.
    """
    starts = line_offsets(raw)
    if not raw.startswith(b"//!", starts[0]):
        return None
    index = 0
    while index + 1 < len(starts):
        line_end = starts[index + 1] if index + 1 < len(starts) else len(raw)
        if not raw[starts[index] : line_end].startswith(b"//!"):
            break
        index += 1
    return starts[index]


def plan_root_blank_lines(
    raw: bytes, record: dict[str, Any], declarations_list: list[Declaration]
) -> tuple[list[Edit], list[str]]:
    edits: list[Edit] = []
    skipped: list[str] = []
    import_names = import_block_names(raw, declarations_list)
    header_end = module_doc_end(raw)
    # The first entity after the module doc may be a declaration or a root container field: a file
    # whose type is `@This()` writes its fields at column 0, and `root_fields` publishes them apart
    # from `root_declarations`. Measuring to the first declaration would then span the whole field
    # block, so the gap ends at whichever entity comes first.
    first_start: int | None = None
    if declarations_list:
        first_start = declarations_list[0].start
    for field in record.get("root_fields", ()):
        start = field["span"]["start"]
        if first_start is None or start < first_start:
            first_start = start
    if header_end is not None and first_start is not None:
        # Two spans, because they hold different prose. What sits directly above the first entity is
        # its own attached comment block, and a `///` line there documents it (upstream writes that
        # shape in 11 compiler and standard-library files). Anything before that block -- including
        # an ordinary `//` note, which `attached_comment_start` claims as part of the block -- is
        # prose this tool may not absorb, move, or delete, and it belongs in the `//!` header.
        attached_start = attached_comment_start(raw, first_start)
        attached = raw[attached_start:first_start]
        for line in attached.splitlines():
            stripped = line.strip()
            if stripped.startswith(b"//") and not stripped.startswith(b"///"):
                line_number = raw.count(b"\n", 0, header_end) + 1
                raise SourceAstError(
                    f"module doc header at line {line_number}: an ordinary comment between the "
                    "doc and the first entity must be folded into the module doc"
                )
        prose = raw[header_end:attached_start].strip(b" \t\r\n")
        if prose:
            line_number = raw.count(b"\n", 0, header_end) + 1
            raise SourceAstError(
                f"module doc header at line {line_number}: prose between the doc and the "
                "first entity must be folded into the module doc"
            )
        gap = raw[header_end:attached_start]
        replacement = gap_replacement(gap, 1)
        if replacement != gap:
            edits.append(
                Edit(
                    start=header_end,
                    end=attached_start,
                    replacement=replacement,
                    description="one blank line after the module doc header",
                    line=raw.count(b"\n", 0, header_end) + 1,
                )
            )
    for previous, current in zip(declarations_list, declarations_list[1:]):
        if import_like(previous, import_names) and import_like(current, import_names):
            # Fields of one container stay dense, and so does the import block: a blank line here
            # opens a visual group inside one module's names, which is what the block's order
            # already says. Collapse it to the single newline that ends the previous declaration.
            gap = raw[previous.end : current.trivia_start]
            replacement = gap_replacement(gap, 1)
        else:
            gap = raw[previous.end : current.trivia_start]
            replacement = gap_replacement(gap, 2)
        if replacement is None:
            skipped.append(
                f"{current.name} at offset {current.start}: the gap holds a free-standing comment"
            )
            continue
        if replacement == gap:
            continue
        edits.append(
            Edit(
                start=previous.end,
                end=current.trivia_start,
                replacement=replacement,
                description=f"one blank line between {previous.name} and {current.name}",
                line=raw.count(b"\n", 0, previous.end) + 1,
            )
        )
    return edits, skipped


def plan_root_field_blank_lines(
    raw: bytes, record: dict[str, Any], declarations_list: list[Declaration]
) -> tuple[list[Edit], list[str]]:
    """Separate the first declaration after the file root's field block.

    A file whose type is `@This()` writes its fields at column 0, and the index publishes them in
    `root_fields` rather than in the declaration list. The nearest entity before a declaration can
    therefore be a field, whose comma is part of the gap; the container rule's punctuation handling
    applies unchanged.
    """
    root_fields = record.get("root_fields", ())
    if not root_fields:
        return [], []
    fields = sorted(
        (
            {"start": field["span"]["start"], "end": field["span"]["end"]}
            for field in root_fields
        ),
        key=lambda field: field["start"],
    )
    edits: list[Edit] = []
    skipped: list[str] = []
    for current in declarations_list:
        previous_field = max(
            (
                field
                for field in fields
                if field["end"] <= current.trivia_start and field["start"] < current.start
            ),
            key=lambda field: field["end"],
            default=None,
        )
        if previous_field is None:
            continue
        previous_declaration = max(
            (
                declaration
                for declaration in declarations_list
                if declaration.end <= current.trivia_start and declaration.start < current.start
            ),
            key=lambda declaration: declaration.end,
            default=None,
        )
        if previous_declaration is not None and previous_declaration.end > previous_field["end"]:
            continue
        gap = raw[previous_field["end"] : current.trivia_start]
        replacement = gap_replacement(gap, 2)
        if replacement is None:
            skipped.append(
                f"{current.name} at offset {current.start}: the gap after the root field holds prose"
            )
            continue
        if replacement == gap:
            continue
        edits.append(
            Edit(
                start=previous_field["end"],
                end=current.trivia_start,
                replacement=replacement,
                description=f"one blank line between the root field block and {current.name}",
                line=raw.count(b"\n", 0, previous_field["end"]) + 1,
            )
        )
    return edits, skipped


def plan_self_ref_field_blank_lines(
    raw: bytes, record: dict[str, Any]
) -> tuple[list[Edit], list[str]]:
    """Separate a container's `@This()` alias from the field block it introduces.

    A file-root type writes its fields after `const T = @This();`, and a named nested container can
    do the same. The field group itself stays dense, so the one blank line after the alias is what
    keeps the alias reading as the container's header. When the first field carries an attached
    comment block, the gap is measured from the comment so the blank line lands above the block; a
    free-standing note the attachment rule refuses is reported, not absorbed.
    """
    edits: list[Edit] = []
    skipped: list[str] = []

    def inspect(
        decls: list[dict[str, Any]],
        fields: list[dict[str, Any]],
        where: str,
    ) -> None:
        entities: list[tuple[str, dict[str, Any]]] = [
            ("decl", item) for item in decls
        ] + [("field", item) for item in fields]
        entities.sort(key=lambda entity: entity[1]["span"]["start"])
        for index, (kind, entity) in enumerate(entities):
            if kind != "decl":
                continue
            text = raw[entity["span"]["start"] : entity["span"]["end"]].strip()
            if SELF_REF.match(text) is None:
                continue
            if index + 1 >= len(entities) or entities[index + 1][0] != "field":
                continue
            field = entities[index + 1][1]
            field_start = field["span"]["start"]
            trivia_start = attached_comment_start(raw, field_start)
            if trivia_start < entity["span"]["end"]:
                trivia_start = field_start
            gap = raw[entity["span"]["end"] : trivia_start]
            replacement = gap_replacement(gap, 2)
            name = entity.get("name", "the self reference")
            if replacement is None:
                skipped.append(
                    f"{where}: the gap between {name} and its field block holds prose"
                )
                continue
            if replacement == gap:
                continue
            edits.append(
                Edit(
                    start=entity["span"]["end"],
                    end=trivia_start,
                    replacement=replacement,
                    description=f"one blank line between {name} and its field block",
                    line=raw.count(b"\n", 0, entity["span"]["end"]) + 1,
                )
            )

    inspect(
        list(record["root_declarations"]),
        list(record.get("root_fields", ())),
        "file root",
    )
    for container in record["containers"]:
        inspect(
            members_for_container(record, container),
            fields_for_container(record, container),
            container["name"],
        )
    return edits, skipped


def find_layout_order_findings(
    raw: bytes, record: dict[str, Any]
) -> list[LayoutOrderFinding]:
    """Return root/container layout-order violations without rewriting the source.

    A file root orders its dense import and import-alias block first, then a `@This()`
    self-reference and its field block when present, then all other declarations. Files without
    the self-reference have no self-reference/field segment. Named containers with a
    self-reference keep the alias-then-field-block shape; their direct declarations include
    members, direct methods and nested containers, read from the source index's spans. Detection
    only, because moving a declaration is a manual ordering decision.
    """
    findings: list[LayoutOrderFinding] = []

    def add(offset: int, message: str) -> None:
        findings.append(LayoutOrderFinding(raw.count(b"\n", 0, offset) + 1, message))

    decls = declarations(record, raw)
    import_names = import_block_names(raw, decls)
    non_test = [item for item in decls if item.kind != "test"]

    first_non_import: Declaration | None = None
    for item in non_test:
        if item.name in import_names:
            if first_non_import is not None:
                add(
                    item.start,
                    f"import or alias {item.name} appears after {first_non_import.name}; imports "
                    "and import aliases must form the leading block",
                )
        elif first_non_import is None:
            first_non_import = item

    self_refs = [
        item
        for item in non_test
        if SELF_REF.match(raw[item.start : item.end].strip()) is not None
    ]
    if self_refs:
        ref = self_refs[0]
        alias = ref.name
        for item in non_test:
            if item is ref or item.name in import_names or item.start >= ref.start:
                continue
            add(
                item.start,
                f"declaration {item.name} appears before the {alias} @This() alias; the alias and "
                "its field block must follow the import/alias block",
            )
        fields = sorted(record.get("root_fields", ()), key=lambda field: field["span"]["start"])
        for field in fields:
            start = field["span"]["start"]
            if start < ref.end:
                field_name = field.get("name")
                name = field_name if isinstance(field_name, str) else "<anonymous>"
                add(
                    start,
                    f"root field {name} appears before the {alias} @This() alias; fields must "
                    "follow the self-reference",
                )
        after_ref = [field for field in fields if field["span"]["start"] > ref.end]
        if after_ref:
            first_field_start = after_ref[0]["span"]["start"]
            last_field_end = after_ref[-1]["span"]["end"]
            for item in non_test:
                if item is ref or item.start <= ref.end or item.name in import_names:
                    continue
                if item.start < first_field_start:
                    add(
                        item.start,
                        f"declaration {item.name} sits between the @This() alias of {alias} and "
                        "its field block; move it after the fields",
                    )
                elif item.start < last_field_end:
                    add(
                        item.start,
                        f"declaration {item.name} appears between the root fields of {alias}; "
                        "move it after the fields",
                    )

    functions_by_id = {function["id"]: function for function in record["functions"]}
    span_containers = containers_for_span_ownership(record)

    def span_contains(outer: dict[str, int], inner: dict[str, int]) -> bool:
        return outer["start"] <= inner["start"] and inner["end"] <= outer["end"]

    def inside_function_body(span: dict[str, int]) -> bool:
        return any(
            span_contains(function["body_span"], span)
            for function in record["functions"]
        )

    # Every direct declaration of a named container: members, direct methods and nested
    # containers. A function is direct when its enclosing function is outside this container; a
    # function-local helper would otherwise be attributed to the container that holds its method.
    # Nested containers inside a function body are local types, not declarations of the container.
    direct_functions: dict[int, list[dict[str, Any]]] = {}
    for function in record["functions"]:
        owner = innermost_container(record, function["span"], span_containers)
        if owner is None or "function" in owner:
            continue
        parent_id = function.get("parent")
        parent = functions_by_id.get(parent_id) if isinstance(parent_id, int) else None
        if parent is not None:
            parent_owner = innermost_container(record, parent["span"], span_containers)
            if parent_owner is not None and parent_owner["id"] == owner["id"]:
                continue
        direct_functions.setdefault(owner["id"], []).append(function)

    named_containers = [
        container
        for container in span_containers
        if "function" not in container and not inside_function_body(container["span"])
    ]
    direct_children: dict[int, list[dict[str, Any]]] = {}
    for container in named_containers:
        candidates = [
            child
            for child in named_containers
            if child is not container and span_contains(container["span"], child["span"])
        ]
        for child in candidates:
            if any(
                other is not child and span_contains(other["span"], child["span"])
                for other in candidates
            ):
                continue
            direct_children.setdefault(container["id"], []).append(child)

    for container in record["containers"]:
        container_decls: list[dict[str, Any]] = [
            *members_for_container(record, container),
            *direct_functions.get(container["id"], ()),
            *direct_children.get(container["id"], ()),
        ]
        fields = sorted(
            fields_for_container(record, container),
            key=lambda field: field["span"]["start"],
        )
        for ref in container_decls:
            span = ref["span"]
            if SELF_REF.match(raw[span["start"] : span["end"]].strip()) is None:
                continue
            next_field = next(
                (field for field in fields if field["span"]["start"] > span["end"]),
                None,
            )
            if next_field is None:
                continue
            field_start = next_field["span"]["start"]
            alias = ref.get("name")
            alias_name = alias if isinstance(alias, str) else container["name"]
            for member in container_decls:
                if member is ref:
                    continue
                start = member["span"]["start"]
                if span["end"] <= start < field_start:
                    name = member.get("name")
                    declaration = name if isinstance(name, str) else "<anonymous>"
                    add(
                        start,
                        f"declaration {declaration} sits between the @This() alias of {alias_name} "
                        "and its field block; move it after the fields",
                    )

    findings.sort(key=lambda finding: finding.line)
    return findings


def plan_container_blank_lines(
    raw: bytes, record: dict[str, Any], declarations_list: list[Declaration]
) -> tuple[list[Edit], list[str]]:
    """Separate container-level functions from whatever declaration precedes them.

    A factory returning an anonymous struct publishes that literal as a separate fact, so its own
    methods get an owner here without changing the named containers every other consumer reads.
    """
    edits: list[Edit] = []
    skipped: list[str] = []
    functions = record["functions"]
    containers = containers_for_span_ownership(record)
    root_starts = {item.start for item in declarations_list}

    functions_by_container: dict[int, list[dict[str, Any]]] = {}
    for function in functions:
        if function["span"]["start"] in root_starts:
            continue
        owner = innermost_container(record, function["span"], containers)
        if owner is None:
            continue
        functions_by_container.setdefault(owner["id"], []).append(function)

    for container in containers:
        owner_functions = sorted(
            functions_by_container.get(container["id"], ()),
            key=lambda function: function["span"]["start"],
        )
        if not owner_functions:
            continue
        previous_entities: list[dict[str, Any]] = [
            *(
                fields_for_container(record, container)
                if "field_start" in container
                else []
            ),
            *members_for_container(record, container),
            *(
                nested
                for nested in record["containers"]
                if nested.get("parent") == container["id"]
            ),
        ]
        # A nested container's fact starts at `struct`, not at `const Name =`; only its end is
        # used here, and its trailing semicolon is part of the gap.
        previous_entities.extend(owner_functions)
        for function in owner_functions:
            start = function["span"]["start"]
            trivia_start = attached_comment_start(raw, start)
            previous = max(
                (
                    entity
                    for entity in previous_entities
                    if entity["span"]["end"] <= trivia_start
                    and entity["span"]["start"] < start
                ),
                key=lambda entity: entity["span"]["end"],
                default=None,
            )
            if previous is None:
                continue
            gap = raw[previous["span"]["end"] : trivia_start]
            replacement = gap_replacement(gap, 2)
            if replacement is None:
                skipped.append(
                    f"{function['name']} at offset {start}: the gap holds a comment or punctuation"
                )
                continue
            if replacement == gap:
                continue
            edits.append(
                Edit(
                    start=previous["span"]["end"],
                    end=trivia_start,
                    replacement=replacement,
                    description=f"one blank line before container function {function['name']}",
                    line=raw.count(b"\n", 0, previous["span"]["end"]) + 1,
                )
            )
    return edits, skipped


def plan_literal_types(
    raw: bytes, record: dict[str, Any]
) -> tuple[list[Edit], list[str]]:
    """Move a literal's type out of the initializer and into the declaration's annotation.

    `var storage = Storage{};` constructs a complete value and then copies it into the
    declaration, while `var storage: Storage = .{};` hands the declaration's storage to the
    literal and initializes it in place. The difference is not only a copy the optimizer usually
    removes: the anonymous form initializes field by field against the destination, so the two
    spellings differ in what a field initializer may read. This rule prefers the anonymous form,
    the spelling the language documents for a value whose type the declaration already states.

    Two shapes yield an edit, and each is a fact rather than a text pattern:

      * a typed literal with no annotation -- the type moves onto the declaration as a copy of its
        own source text, so `Foo`, `[3]u8` and `@TypeOf(other)` all arrive spelled as written;
      * a typed literal whose annotation names the same type -- the redundant type in front of the
        brace is dropped, since moving it would only repeat what is already there.

    An anonymous literal is already in the preferred shape and yields nothing.

    Rewrites are declined, with a reason, where the substitution is not the same program: an
    inferred array length (`[_]u8{}` cannot become `x: [_]u8 = .{}`, which the compiler rejects as
    "unable to infer array size"), a container declared inside the literal's type expression (its
    text names no type that the annotation could repeat), a type whose text does not match the
    annotation after whitespace is removed (a different coercion, or a different type spelled the
    same way), and a comment between the type and the literal's brace (the rewrite deletes that
    range, so the comment would be lost rather than moved).
    """
    edits: list[Edit] = []
    skipped: list[str] = []

    def text(span: dict[str, int]) -> str:
        return raw[span["start"] : span["end"]].decode("utf-8")

    def collapsed(value: str) -> str:
        return "".join(value.split())

    def carries_prose(span: dict[str, int]) -> bool:
        """Whether a slice of source holds anything but code.

        The check runs on the blanked text: a comment is replaced by spaces, a string literal by
        spaces, and the comparison is between the two slices of the same length. A span whose
        blanked form differs from its raw form has prose inside it.
        """
        if span["end"] <= span["start"]:
            return False
        raw_slice = raw[span["start"] : span["end"]].decode("utf-8")
        return strip_comments(raw_slice) != raw_slice

    for fact in initializers(record):
        span = fact["span"]
        line = raw.count(b"\n", 0, span["start"]) + 1
        name = text(fact["name_span"]) if fact["name_span"]["end"] > fact["name_span"]["start"] else "<unnamed>"
        annotation = text(fact["annotation_span"])
        literal_type = text(fact["type_span"])

        if fact["type_span"]["end"] <= fact["type_span"]["start"]:
            continue

        if fact["inferred_length"]:
            skipped.append(
                f"{name} at line {line}: {literal_type.strip()} infers its length, and an "
                "annotation cannot spell `_`"
            )
            continue

        if fact["anonymous_type"]:
            skipped.append(
                f"{name} at line {line}: {literal_type.strip()} declares a type in place, "
                "which no annotation can name"
            )
            continue

        # The rewrite deletes everything between the type and the literal's brace, so prose there
        # -- a comment after the type, a comment inside the type -- would be deleted rather than
        # moved. A comment inside the type expression alone would also ride into the annotation,
        # which is the same loss in the other direction.
        removal = {"start": fact["type_span"]["start"], "end": fact["brace_span"]["start"]}
        if carries_prose(removal):
            skipped.append(
                f"{name} at line {line}: a comment sits between the type and the literal's "
                "brace, where the rewrite would delete it"
            )
            continue

        if annotation:
            if collapsed(annotation) != collapsed(literal_type):
                skipped.append(
                    f"{name} at line {line}: the annotation spells {annotation.strip()} and the "
                    f"literal {literal_type.strip()}; the two are not interchangeable"
                )
                continue
            edits.append(
                Edit(
                    start=fact["type_span"]["start"],
                    end=fact["brace_span"]["start"],
                    replacement=b".",
                    description=(
                        f"drop the redundant {literal_type.strip()} from the initializer of {name}"
                    ),
                    line=line,
                )
            )
            continue

        # The type goes where the name is, after any `align(...)`/`linksection(...)` clause would
        # be, which is the grammar's own order: `const name: T align(8) = ...`. The literal's type
        # is inserted directly behind the name, and the literal itself loses it.
        name_end = fact["name_span"]["end"]
        type_start = fact["type_span"]["start"]
        brace_start = fact["brace_span"]["start"]
        edits.append(
            Edit(
                start=name_end,
                end=name_end,
                replacement=f": {literal_type}".encode("utf-8"),
                description=f"annotate {name} with the type its literal spells",
                line=line,
            )
        )
        edits.append(
            Edit(
                start=type_start,
                end=brace_start,
                replacement=b".",
                description=f"drop the type from the initializer of {name}",
                line=line,
            )
        )
    return edits, skipped


def plan_function_local_containers(
    raw: bytes, record: dict[str, Any]
) -> tuple[list[Edit], list[str]]:
    """Separate the named containers declared inside one function body.

    A generic factory returns an anonymous `struct { ... }`, so the index publishes the named
    containers inside that literal (the literal has a synthetic fact of its own, not a named
    container that could own them) together with the function body that holds them. Grouping
    body gives the container rule its missing input: one blank line between consecutive children,
    and one between a local declaration and the `return struct {` line that follows it. The
    introducing statement comes from the indexed return fact, not from preceding line text. Only a
    line that directly follows a `const`/`var` is rewritten; a comment or a blank line already
    present is left alone.
    """
    edits: list[Edit] = []
    skipped: list[str] = []
    starts = line_offsets(raw)
    containers = record["containers"]
    anonymous_by_function: dict[int, list[dict[str, Any]]] = {}
    for container in record.get("anonymous_containers", ()):
        anonymous_by_function.setdefault(container["function"], []).append(container)

    for function in record["functions"]:
        returned_anonymous = anonymous_by_function.get(function["id"], ())
        body_start = function["body_span"]["start"]
        body_end = function["body_span"]["end"]
        inner = [
            container
            for container in containers
            if body_start <= container["span"]["start"]
            and container["span"]["end"] <= body_end
        ]
        if not inner:
            continue
        # A local helper container inside an ordinary function does not make that function a
        # container factory. Apply the rule only when the function actually returns a container:
        # an anonymous `return struct { ... }` the index publishes separately, or a local named
        # container (`const Deep = struct { ... }; return Deep;`).
        container_returns = [
            statement
            for statement in record["return_statements"]
            if statement.get("function") == function["id"]
            and statement["expr_span"]["start"] != statement["expr_span"]["end"]
        ]

        def returns_container(statement: dict[str, Any]) -> bool:
            span = statement["expr_span"]
            for container in returned_anonymous:
                container_span = container["span"]
                if (
                    span["start"] <= container_span["start"]
                    and container_span["end"] <= span["end"]
                ):
                    return True
            returned_text = raw[span["start"] : span["end"]].strip()
            return any(
                returned_text == container["name"].encode("utf-8")
                for container in inner
            )

        if not any(returns_container(statement) for statement in container_returns):
            continue
        inner_ids = {container["id"] for container in inner}
        roots = sorted(
            (
                container
                for container in inner
                if container.get("parent") not in inner_ids
            ),
            key=lambda container: container["span"]["start"],
        )
        if not roots:
            continue
        for previous, current in zip(roots, roots[1:]):
            trivia_start = attached_comment_start(raw, current["span"]["start"])
            if trivia_start <= previous["span"]["end"]:
                continue
            gap = raw[previous["span"]["end"] : trivia_start]
            replacement = gap_replacement(gap, 2)
            if replacement is None:
                skipped.append(
                    f"{function['name']}: the gap between {previous['name']} and "
                    f"{current['name']} holds prose"
                )
                continue
            if replacement == gap:
                continue
            edits.append(
                Edit(
                    start=previous["span"]["end"],
                    end=trivia_start,
                    replacement=replacement,
                    description=(
                        f"one blank line between {previous['name']} and {current['name']}"
                    ),
                    line=raw.count(b"\n", 0, previous["span"]["end"]) + 1,
                )
            )
        # The child with the largest end answers both arms: it is inside the returned expression
        # when any child is, and it is the declaration the introducing `return` has to follow.
        outermost_child = max(roots, key=lambda container: container["span"]["end"])
        statement_start = introducing_return_start(
            record, function["id"], outermost_child["span"]
        )
        if statement_start is None:
            continue
        return_start = line_start_of(starts, statement_start)
        newline = raw.rfind(b"\n", body_start, return_start)
        if newline < 0 or newline + 1 != return_start:
            continue
        previous_start = raw.rfind(b"\n", body_start, newline) + 1
        previous_text = raw[previous_start:newline].strip()
        if not previous_text.startswith((b"const ", b"var ")):
            continue
        edits.append(
            Edit(
                start=newline,
                end=return_start,
                replacement=b"\n\n",
                description=(
                    f"one blank line before the returned container in {function['name']}"
                ),
                line=raw.count(b"\n", 0, newline) + 1,
            )
        )
    return edits, skipped


def plan_blank_lines(
    raw: bytes, record: dict[str, Any]
) -> tuple[list[Edit], list[str]]:
    declarations_list = declarations(record, raw)
    root_edits, root_skipped = plan_root_blank_lines(raw, record, declarations_list)
    field_edits, field_skipped = plan_root_field_blank_lines(raw, record, declarations_list)
    self_edits, self_skipped = plan_self_ref_field_blank_lines(raw, record)
    local_edits, local_skipped = plan_function_local_containers(raw, record)
    container_edits, container_skipped = plan_container_blank_lines(
        raw, record, declarations_list
    )
    combined = root_edits + field_edits + self_edits + local_edits + container_edits
    combined.sort(key=lambda edit: edit.start)
    for previous, current in zip(combined, combined[1:]):
        if current.start < previous.end:
            raise SourceAstError("layout: a self-reference rewrite overlaps another rewrite")
    return combined, root_skipped + field_skipped + self_skipped + local_skipped + container_skipped


def index_staged_files(staged: dict[pathlib.Path, bytes]) -> dict[pathlib.Path, dict[str, Any]]:
    """Index rewritten bytes through a temporary copy, so planning can run a second time."""
    if not staged:
        return {}
    with tempfile.TemporaryDirectory(prefix="tidy-zig-layout-") as directory:
        paths: dict[pathlib.Path, pathlib.Path] = {}
        for index, (original, data) in enumerate(sorted(staged.items())):
            temporary = pathlib.Path(directory) / f"{index:03d}-{original.name}"
            temporary.write_bytes(data)
            paths[original] = temporary
        records = load_files([str(paths[original]) for original in sorted(paths)])
        return {
            original: records[str(paths[original])]
            for original in sorted(paths)
        }


def display_path(path: pathlib.Path) -> str:
    try:
        return str(path.relative_to(REPO_ROOT))
    except ValueError:
        return str(path)


def identifier_tokens(raw: bytes, start: int, end: int):
    """Yield (name, offset) for every code identifier in `[start, end)`.

    Comments, strings, character literals and `\\` multiline strings are skipped: a name quoted
    in prose is not a reference, and treating it as one would keep a dead declaration alive forever.

    A name after `.` is reported like any other. `AirView.tagOf` references `AirView`, but it also
    names `tagOf`, and a reader of a file cannot tell `Tree.walkBody(...)` from `self.walkBody(...)`
    without resolving the binding -- while both spell a file-scope `walkBody` that really is called
    from that line. Dropping the after-dot token would report every file-scope helper this file
    calls through a receiver as dead.
    """
    index = start
    while index < end:
        byte = raw[index]
        if byte == 0x2F and index + 1 < end and raw[index + 1] == 0x2F:  # //
            newline = raw.find(b"\n", index, end)
            index = end if newline < 0 else newline + 1
            continue
        if byte == 0x22:  # "
            index += 1
            while index < end:
                if raw[index] == 0x5C:
                    index += 2
                    continue
                if raw[index] == 0x22:
                    index += 1
                    break
                index += 1
            continue
        if byte == 0x27:  # '
            index += 1
            while index < end:
                if raw[index] == 0x5C:
                    index += 2
                    continue
                if raw[index] == 0x27:
                    index += 1
                    break
                index += 1
            continue
        if byte == 0x5C and index + 1 < end and raw[index + 1] == 0x5C:  # \\
            newline = raw.find(b"\n", index, end)
            index = end if newline < 0 else newline + 1
            continue
        if byte == 0x5F or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A:
            token_start = index
            index += 1
            while index < end:
                byte = raw[index]
                if byte == 0x5F or 0x41 <= byte <= 0x5A or 0x61 <= byte <= 0x7A or 0x30 <= byte <= 0x39:
                    index += 1
                else:
                    break
            yield raw[token_start:index].decode("ascii"), token_start
            continue
        index += 1


def root_declarations(raw: bytes, record: dict[str, Any]) -> list[RootDeclaration]:
    """Return the file-scope declarations whose liveness a reader of this file can check.

    Every named file-scope `const`, `var`, and `fn` is here, not only imports and type aliases.
    Zig has no package privacy, so a private declaration is reachable only from its own file: what
    no text there spells is invisible to the compiler and to every functional test, which makes it
    the same surplus an unused import is and one rule enough for both.

    `test` and `comptime` are excluded by kind: neither binds a name that other text can spell.
    """
    found: list[RootDeclaration] = []
    for declaration in declarations(record, raw):
        if declaration.kind not in DECLARATION_KINDS:
            continue
        name = declaration.fact.get("name")
        if not isinstance(name, str) or not IDENTIFIER.fullmatch(name):
            continue
        found.append(
            RootDeclaration(
                declaration=declaration,
                name=name,
                is_import=declaration.is_import,
            )
        )
    return found


def foreign_member_offsets(
    record: dict[str, Any], source: bytes
) -> set[int]:
    """Return the name offsets of member reads whose base is a container this file declares.

    `Tree.InstTable` reads a member of the file-root container `Tree`; it does not name this
    file's `InstTable`. Resolving that needs the base's kind, which the expression facts carry and
    a text scan cannot see, so the offsets come from the index. A base the index reports as neither
    a container nor a call is left alone: an imported module's member (`FailureChannel.log`) and a
    variable's (`self.helper`, `layout.deinit`) both keep a same-named declaration alive, because
    the scan cannot tell their receiver apart without typing every local.
    """
    containers = {item["name"] for item in record["containers"]}
    offsets: set[int] = set()
    for fact in record["token_facts"]:
        if fact["kind"] != "member":
            continue
        base = fact["base"]
        if base["start"] == base["end"]:
            continue
        if source[base["start"] : base["end"]].decode("ascii", "replace") in containers:
            offsets.add(fact["name"]["start"])
    return offsets


def find_unused_declarations(raw: bytes, record: dict[str, Any]) -> list[RootDeclaration]:
    """Return file-scope declarations no reachable code references.

    A declaration is live when some identifier token spells its name outside the declaration's own
    span. The token set comes from `identifier_tokens`, so a comment or a string that happens to
    spell the name is not a reference; the token after a dot is, because `self.helper()` and
    `Tree.helper()` both name this file's `helper`.

    A declaration used only from another dead declaration is dead as well: a helper called
    exclusively by an unused helper is unused. The fixed point is what makes that true -- every
    round recomputes liveness against the set that has already gone dead, and an offset inside a
    gone span stops counting as a reference. This is also what propagates the import graph: an
    alias's right-hand side names its module inside the alias's own statement, so the module stays
    alive exactly while the alias does.

    `pub` and `export` are kept unconditionally. Both are "the consumer is not text in this file",
    but for two different reasons, and the two tools that ask must not be confused:

      * `export` publishes a C ABI symbol, so its consumer is the linker and can never be a name
        this file spells. The question here is "is this declaration used at all", and a
        declaration whose only use is being exported is used. Removing such a declaration deletes
        the symbol, so this detector must not report it.
      * `pub` makes the declaration nameable from another `.zig`, which is outside this file too.
        The `pub-visibility` gate asks a different question -- is this `pub` earned by a caller
        somewhere -- and it deliberately does not exempt `export`, so a `pub export fn` nothing
        elsewhere names is reported there as a surplus `pub`. `export` alone still publishes the
        symbol, so dropping that `pub` costs no ABI.

    No other keyword does either job: `extern` only says the symbol is defined elsewhere and grants
    no visibility of its own, so `extern fn helper()` is exactly as file-private as `fn helper()`
    until something in this file calls it.
    """
    found = root_declarations(raw, record)
    spans = {item.name: (item.declaration.start, item.declaration.end) for item in found}
    references: dict[str, list[int]] = {name: [] for name in spans}
    foreign = foreign_member_offsets(record, raw)
    for name, offset in identifier_tokens(raw, 0, len(raw)):
        if name in references and offset not in foreign:
            references[name].append(offset)

    kept = {
        item.name
        for item in found
        if raw.startswith((b"pub ", b"export "), item.declaration.start)
    }

    dead: set[str] = set()
    changed = True
    while changed:
        changed = False
        gone = [spans[name] for name in dead]
        for item in found:
            name = item.name
            if name in dead or name in kept:
                continue
            start, end = spans[name]
            if not any(
                (offset < start or offset >= end)
                and not any(gone_start <= offset < gone_end for gone_start, gone_end in gone)
                for offset in references[name]
            ):
                dead.add(name)
                changed = True
    return [item for item in found if item.name in dead]


def plan_files(
    paths: list[pathlib.Path],
    records: dict[str, dict[str, Any]],
    *,
    tests_to_end: bool,
    blank_lines: bool,
    literal_types: bool,
    verbose: bool,
) -> list[FilePlan]:
    raw_by_path = {path: path.read_bytes() for path in paths}
    staged: dict[pathlib.Path, bytes] = {}
    moved_by_path: dict[pathlib.Path, list[Declaration]] = {}
    for path in paths:
        raw = raw_by_path[path]
        record = records[str(path)]
        declarations_list = declarations(record, raw)
        if tests_to_end:
            rewritten, moved = move_tests_to_end(raw, declarations_list)
        else:
            rewritten, moved = raw, []
        staged[path] = rewritten
        moved_by_path[path] = moved

    edits_by_path: dict[pathlib.Path, list[Edit]] = {path: [] for path in paths}
    if blank_lines or literal_types:
        # A test move changes byte offsets, so the second plan reads the index of the staged
        # bytes rather than shifting the first plan's spans by hand.
        moved_paths = {path: staged[path] for path in paths if moved_by_path[path]}
        staged_records = index_staged_files(moved_paths)
        for path in paths:
            record = staged_records.get(path, records[str(path)])
            edits: list[Edit] = []
            if blank_lines:
                blank_edits, skipped = plan_blank_lines(staged[path], record)
                edits.extend(blank_edits)
                if verbose:
                    for message in skipped:
                        print(f"skip {display_path(path)}: {message}", file=sys.stderr)
            if literal_types:
                literal_edits, skipped = plan_literal_types(staged[path], record)
                edits.extend(literal_edits)
                if verbose:
                    for message in skipped:
                        print(f"keep {display_path(path)}: {message}", file=sys.stderr)
            edits.sort(key=lambda edit: edit.start)
            staged[path] = apply_edits(staged[path], edits)
            edits_by_path[path] = edits

    return [
        FilePlan(
            path=path,
            original=raw_by_path[path],
            rewritten=staged[path],
            moved_tests=moved_by_path[path],
            edits=edits_by_path[path],
        )
        for path in paths
    ]


def verify_plans(
    plans: list[FilePlan], *, tests_to_end: bool, blank_lines: bool, literal_types: bool
) -> None:
    """Re-index the rewritten bytes and prove a second pass has nothing left to do."""
    changed = {plan.path: plan.rewritten for plan in plans if plan.changed}
    if not changed:
        return
    records = index_staged_files(changed)
    problems = []
    for plan in plans:
        if not plan.changed:
            continue
        record = records[plan.path]
        raw = plan.rewritten
        if tests_to_end:
            declarations_list = declarations(record, raw)
            _, moved = move_tests_to_end(raw, declarations_list)
            if moved:
                problems.append(f"{plan.path}: a second pass still moves {len(moved)} test block(s)")
        if blank_lines:
            edits, _ = plan_blank_lines(raw, record)
            if edits:
                problems.append(f"{plan.path}: a second pass still plans {len(edits)} edit(s)")
        if literal_types:
            edits, _ = plan_literal_types(raw, record)
            if edits:
                problems.append(
                    f"{plan.path}: a second pass still rewrites {len(edits)} literal type(s)"
                )
    if problems:
        raise SourceAstError("layout: the rewrite is not idempotent: " + "; ".join(problems))


def write_file(path: pathlib.Path, data: bytes) -> None:
    mode = path.stat().st_mode
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=path.parent
    )
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(data)
        os.chmod(temporary_name, mode)
        os.replace(temporary_name, path)
    except BaseException:
        try:
            os.unlink(temporary_name)
        except FileNotFoundError:
            pass
        raise


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    if args.check and args.apply:
        print("tidy-zig-layout: --check and --apply are exclusive", file=sys.stderr)
        return 2
    if args.order is not None and args.order_dump is not None:
        print("tidy-zig-layout: --order and --order-dump are exclusive", file=sys.stderr)
        return 2
    if args.order is not None or args.order_dump is not None:
        if args.check:
            print("tidy-zig-layout: --check is not an order mode", file=sys.stderr)
            return 2
        try:
            return order_dump(args) if args.order_dump is not None else order_apply(args)
        except SourceAstError as error:
            print(f"tidy-zig-layout: {error}", file=sys.stderr)
            return 2
    if args.unused_decls:
        try:
            paths = source_paths(args.root)
            records = load_files([str(path) for path in paths])
            findings = []
            for path in paths:
                raw = path.read_bytes()
                for item in find_unused_declarations(raw, records[str(path)]):
                    start = item.declaration.start
                    findings.append((path, raw.count(b"\n", 0, start) + 1, item))
        except SourceAstError as error:
            print(f"tidy-zig-layout: {error}", file=sys.stderr)
            return 2
        for path, line, item in findings:
            spelling = "import" if item.is_import else "declaration"
            print(f"{display_path(path)}:{line}: unused {spelling} {item.name}")
        if findings:
            print(f"tidy-zig-layout: {len(findings)} unused declaration(s)")
            return 1
        print("tidy-zig-layout: no unused declarations")
        return 0

    if args.literal_check:
        try:
            paths = source_paths(args.root)
            records = load_files([str(path) for path in paths])
            findings = []
            for path in paths:
                raw = path.read_bytes()
                edits, _ = plan_literal_types(raw, records[str(path)])
                for edit in edits:
                    findings.append((path, edit.line, edit.description))
        except SourceAstError as error:
            print(f"tidy-zig-layout: {error}", file=sys.stderr)
            return 2
        # One finding per rewrite, not per declaration: a declaration whose type moves is two
        # edits, and reporting half of it would describe a source state that never exists.
        declarations = {(path, line) for path, line, _ in findings}
        for path, line, description in findings:
            print(f"{display_path(path)}:{line}: {description}")
        if findings:
            print(
                f"tidy-zig-layout: {len(declarations)} declaration(s) still spell the literal's "
                "type; run with --literal-types --apply"
            )
            return 1
        print("tidy-zig-layout: no typed literals to rewrite")
        return 0

    if not args.tests_to_end and not args.blank_lines and not args.literal_types:
        args.tests_to_end = True
        args.blank_lines = True
        args.literal_types = True

    try:
        paths = source_paths(args.root)
        records = load_files([str(path) for path in paths])
        order_findings: list[tuple[pathlib.Path, LayoutOrderFinding]] = []
        for path in paths:
            raw = path.read_bytes()
            for finding in find_layout_order_findings(raw, records[str(path)]):
                order_findings.append((path, finding))
        for path, finding in order_findings:
            print(f"{display_path(path)}:{finding.line}: {finding.message}")
        if order_findings:
            print(
                f"tidy-zig-layout: {len(order_findings)} root layout order finding(s); "
                "reorder them manually"
            )
            return 1
        plans = plan_files(
            paths,
            records,
            tests_to_end=args.tests_to_end,
            blank_lines=args.blank_lines,
            literal_types=args.literal_types,
            verbose=args.verbose,
        )
        verify_plans(
            plans,
            tests_to_end=args.tests_to_end,
            blank_lines=args.blank_lines,
            literal_types=args.literal_types,
        )
    except SourceAstError as error:
        print(f"tidy-zig-layout: {error}", file=sys.stderr)
        return 2

    changed = [plan for plan in plans if plan.changed]
    moved_total = sum(len(plan.moved_tests) for plan in plans)
    edit_total = sum(len(plan.edits) for plan in plans)
    for plan in changed:
        relative = display_path(plan.path)
        print(
            f"{relative}: {len(plan.moved_tests)} test block(s), "
            f"{len(plan.edits)} layout edit(s)"
        )
        if args.verbose:
            for test in plan.moved_tests:
                line = plan.original.count(b"\n", 0, test.start) + 1
                print(f"  move test {test.name} from line {line} to the end")
            for edit in plan.edits:
                print(f"  line {edit.line}: {edit.description}")

    if not changed:
        print("tidy-zig-layout: no changes")
        return 0
    if args.check:
        print(
            f"tidy-zig-layout: {len(changed)} file(s), {moved_total} test block(s), "
            f"{edit_total} layout edit(s) still pending; run with --apply"
        )
        return 1
    if not args.apply:
        print(
            f"tidy-zig-layout: {len(changed)} file(s), {moved_total} test block(s), "
            f"{edit_total} layout edit(s); dry run, pass --apply to write"
        )
        return 0

    for plan in changed:
        write_file(plan.path, plan.rewritten)
    print(
        f"tidy-zig-layout: wrote {len(changed)} file(s), moved {moved_total} test block(s), "
        f"applied {edit_total} layout edit(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
