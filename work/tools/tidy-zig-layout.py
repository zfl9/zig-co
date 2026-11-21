#!/usr/bin/env python3
"""Normalize blank lines and move top-level test blocks to the end of Zig files.

The source index supplies every top-level declaration's span, so the tool never guesses a scope
from indentation or counts braces. It makes two independent layout decisions:

  * imports keep their existing grouping; one blank line separates the last import from the
    first declaration;
  * every pair of top-level declarations has exactly one blank line between them, including the
    declaration's directly attached `///` or `//` comment block;
  * a declaration after the file root's field block is separated from that block;
  * a container's self-reference (`const T = @This();`) is separated from its field block by one
    blank line, so the alias reads as the container's header;
  * inside a container, functions get the same one-line separation from their preceding field,
    member or function, while field groups stay dense;
  * top-level `test` blocks move to the end of the file as one trailing group, in source order,
    with their attached comments.

Only whitespace-only gaps (optionally ending in the field comma or container semicolon that ends
the preceding declaration) are rewritten. A gap holding a section banner or a free-standing
comment is left alone and reported, because deleting prose is not a layout decision.

The tool is a dry run unless `--apply` is passed. Before writing it re-indexes the rewritten bytes
and proves that a second planning pass finds nothing to do, so a write that would not be idempotent
fails instead of landing.

`--unused-imports` switches the tool to detection: it reports every top-level import or type
alias that no reachable code references, and exits 1 when it finds one. An import used only by
another unused import is itself unused, so the check follows the import graph rather than counting
occurrences naively. Detection does not rewrite; `--apply` is ignored in this mode.

Usage:
    python3 work/tools/tidy-zig-layout.py [--root DIR] [--apply] [--tests-to-end]
        [--blank-lines] [--verbose] [--unused-imports]

Exit status is 0 on a successful dry run or apply, 1 when --unused-imports finds a dead import,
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

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    fields_for_container,
    innermost_container,
    load_files,
    members_for_container,
)

DEFAULT_ROOT = REPO_ROOT / "src" / "z_lowering"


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
class ImportUse:
    """One top-level import or type alias and the names its right-hand side references."""

    declaration: Declaration
    name: str
    dependencies: tuple[str, ...]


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
        default=DEFAULT_ROOT,
        help="file or directory to lay out (default: the lowering pass source directory)",
    )
    parser.add_argument(
        "--apply",
        action="store_true",
        help="write the rewritten files (default: report the plan only)",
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
        "-v",
        "--verbose",
        action="store_true",
        help="list every moved test block, whitespace edit, or unused import",
    )
    parser.add_argument(
        "--unused-imports",
        action="store_true",
        help="report top-level imports and type aliases no reachable code references",
    )
    return parser.parse_args(argv)


def source_paths(root: pathlib.Path) -> list[pathlib.Path]:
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


def attached_comment_start(raw: bytes, declaration_start: int) -> int:
    """Return the first byte of the comment block written directly above a declaration.

    Only a contiguous block is attached. A blank line between a comment and the declaration makes
    the comment free-standing prose that a blank-line rule must not move or absorb, and a section
    banner or the file's `//!` header is a boundary rather than a declaration's documentation.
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
        if stripped.startswith(b"//!") or stripped.startswith(b"// ==== "):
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


ALIAS_DECL = re.compile(rb"^(?:pub\s+)?const\s+\w+\s*=\s*\w+\.\w+\s*;?$")
SELF_REF = re.compile(rb"^(?:pub\s+)?const\s+[A-Za-z_][A-Za-z0-9_]*\s*=\s*@This\(\)\s*;?$")


def import_like(raw: bytes, declaration: Declaration) -> bool:
    """Whether a declaration belongs to the import block.

    A module import and a `const Type = Module.Member;` alias are one block: separating them with
    blank lines turns six imports into twelve visual groups and hides which module owns which name.
    """
    return declaration.is_import or (
        ALIAS_DECL.match(raw[declaration.start : declaration.end]) is not None
    )


def plan_root_blank_lines(
    raw: bytes, declarations_list: list[Declaration]
) -> tuple[list[Edit], list[str]]:
    edits: list[Edit] = []
    skipped: list[str] = []
    for previous, current in zip(declarations_list, declarations_list[1:]):
        if import_like(raw, previous) and import_like(raw, current):
            # Two module imports may be separated by a blank line that marks a group (upstream,
            # internal, re-exports); that grouping is the file's organization, not a layout
            # decision. An alias belongs to the module it names, so it stays dense with the
            # import block instead of opening a visual group of its own.
            if previous.is_import and current.is_import:
                continue
            gap = raw[previous.end : current.trivia_start]
            replacement = gap_replacement(gap, 1)
        else:
            gap = raw[previous.end : current.trivia_start]
            replacement = gap_replacement(gap, 2)
        if replacement is None:
            skipped.append(
                f"{current.name} at offset {current.start}: the gap holds a comment or banner"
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
    banner or other prose the attachment rule refuses is reported, not absorbed.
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


def plan_container_blank_lines(
    raw: bytes, record: dict[str, Any], declarations_list: list[Declaration]
) -> tuple[list[Edit], list[str]]:
    """Separate container-level functions from whatever declaration precedes them."""
    edits: list[Edit] = []
    skipped: list[str] = []
    functions = record["functions"]
    containers = record["containers"]
    root_starts = {item.start for item in declarations_list}

    functions_by_container: dict[int, list[dict[str, Any]]] = {}
    for function in functions:
        if function["span"]["start"] in root_starts:
            continue
        owner = innermost_container(record, function["span"])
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
            *fields_for_container(record, container),
            *members_for_container(record, container),
            *(
                nested
                for nested in containers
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


def plan_blank_lines(
    raw: bytes, record: dict[str, Any]
) -> tuple[list[Edit], list[str]]:
    declarations_list = declarations(record, raw)
    root_edits, root_skipped = plan_root_blank_lines(raw, declarations_list)
    field_edits, field_skipped = plan_root_field_blank_lines(raw, record, declarations_list)
    self_edits, self_skipped = plan_self_ref_field_blank_lines(raw, record)
    container_edits, container_skipped = plan_container_blank_lines(
        raw, record, declarations_list
    )
    combined = root_edits + field_edits + self_edits + container_edits
    combined.sort(key=lambda edit: edit.start)
    for previous, current in zip(combined, combined[1:]):
        if current.start < previous.end:
            raise SourceAstError("layout: a self-reference rewrite overlaps another rewrite")
    return combined, root_skipped + field_skipped + self_skipped + container_skipped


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
    """Yield (name, offset) for code identifiers in `[start, end)`.

    Comments, strings, character literals and `\\` multiline strings are skipped: a name quoted
    in prose is not a reference, and treating it as one would keep a dead import alive forever.
    A member name after `.` is skipped for the same reason: `AirView.tagOf` references `AirView`,
    not a top-level `tagOf`.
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
            if token_start == start or raw[token_start - 1] != 0x2E:
                yield raw[token_start:index].decode("ascii"), token_start
            continue
        index += 1


def import_uses(raw: bytes, record: dict[str, Any]) -> list[ImportUse]:
    """Return the file's top-level imports and simple member aliases."""
    uses = []
    for declaration in declarations(record, raw):
        text = raw[declaration.start : declaration.end]
        if declaration.is_import:
            if text.lstrip().startswith(b"pub "):
                continue
            uses.append(ImportUse(declaration, declaration.name, ()))
            continue
        if declaration.kind != "const":
            continue
        match = re.match(
            rb"^(?:pub\s+)?const\s+(\w+)\s*=\s*([A-Za-z_]\w*)\.([A-Za-z_]\w*)\s*;?$",
            text,
        )
        if match is None or text.lstrip().startswith(b"pub "):
            continue
        name = match.group(1).decode("ascii")
        uses.append(ImportUse(declaration, name, (match.group(2).decode("ascii"),)))
    return uses


def find_unused_imports(raw: bytes, record: dict[str, Any]) -> list[ImportUse]:
    """Return imports no reachable code references, following the import graph."""
    uses = import_uses(raw, record)
    by_name = {use.name: use for use in uses}
    spans = [(use.declaration.start, use.declaration.end) for use in uses]
    roots: set[str] = set()
    for name, offset in identifier_tokens(raw, 0, len(raw)):
        if name in by_name and not any(start <= offset < end for start, end in spans):
            roots.add(name)
    used = set(roots)
    # A name referenced only from another import is reachable only when that import is reachable.
    changed = True
    while changed:
        changed = False
        for use in uses:
            if use.name not in used:
                continue
            for dependency in use.dependencies:
                if dependency in by_name and dependency not in used:
                    used.add(dependency)
                    changed = True
    return [use for use in uses if use.name not in used]


def plan_files(
    paths: list[pathlib.Path],
    records: dict[str, dict[str, Any]],
    *,
    tests_to_end: bool,
    blank_lines: bool,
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
    if blank_lines:
        # A test move changes byte offsets, so the second plan reads the index of the staged
        # bytes rather than shifting the first plan's spans by hand.
        moved_paths = {path: staged[path] for path in paths if moved_by_path[path]}
        staged_records = index_staged_files(moved_paths)
        for path in paths:
            record = staged_records.get(path, records[str(path)])
            edits, skipped = plan_blank_lines(staged[path], record)
            if verbose:
                for message in skipped:
                    print(f"skip {display_path(path)}: {message}", file=sys.stderr)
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


def verify_plans(plans: list[FilePlan], *, tests_to_end: bool, blank_lines: bool) -> None:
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
    if args.unused_imports:
        try:
            paths = source_paths(args.root)
            records = load_files([str(path) for path in paths])
            findings = []
            for path in paths:
                raw = path.read_bytes()
                for use in find_unused_imports(raw, records[str(path)]):
                    findings.append((path, raw.count(b"\n", 0, use.declaration.start) + 1, use.name))
        except SourceAstError as error:
            print(f"tidy-zig-layout: {error}", file=sys.stderr)
            return 2
        for path, line, name in findings:
            print(f"{display_path(path)}:{line}: unused import {name}")
        if findings:
            print(f"tidy-zig-layout: {len(findings)} unused import(s)")
            return 1
        print("tidy-zig-layout: no unused imports")
        return 0

    if not args.tests_to_end and not args.blank_lines:
        args.tests_to_end = True
        args.blank_lines = True

    try:
        paths = source_paths(args.root)
        records = load_files([str(path) for path in paths])
        plans = plan_files(
            paths,
            records,
            tests_to_end=args.tests_to_end,
            blank_lines=args.blank_lines,
            verbose=args.verbose,
        )
        verify_plans(
            plans,
            tests_to_end=args.tests_to_end,
            blank_lines=args.blank_lines,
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
            f"{len(plan.edits)} blank-line edit(s)"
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
    if not args.apply:
        print(
            f"tidy-zig-layout: {len(changed)} file(s), {moved_total} test block(s), "
            f"{edit_total} blank-line edit(s); dry run, pass --apply to write"
        )
        return 0

    for plan in changed:
        write_file(plan.path, plan.rewritten)
    print(
        f"tidy-zig-layout: wrote {len(changed)} file(s), moved {moved_total} test block(s), "
        f"applied {edit_total} blank-line edit(s)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
