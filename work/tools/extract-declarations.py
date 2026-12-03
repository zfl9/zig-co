#!/usr/bin/env python3
"""Move complete declarations between Zig files without retyping them.

A split this large is not a job for a conversation: the tool reads the source index for exact byte
spans, carries the original bytes across verbatim, and proves before writing that every selected
span is disjoint and that the kept bytes plus the moved bytes rebuild the original file. A manifest
line selects either a top-level declaration by name (`decl:Name`) or an exact inclusive line range
(`lines:START:END`) for shapes the index does not publish, such as `test` blocks.

The manifest is tab-separated:

    source-file<TAB>target-file<TAB>decl:Name[TAB]unwrap:Name[TAB]preamble:PATH[TAB]pub-names:A,B
    source-file<TAB>target-file<TAB>lines:START:END

Paths are repository-relative. `unwrap:Name` turns a moved `const Name = struct { ... };` into
`const Name = @This();` so the file itself is the type, as the layout convention requires. The
self-reference stays private even under `--pub-declarations`: `@import("Name.zig")` already exposes
the type, and a `pub` alias only adds a duplicate export (`pub-visibility` rejects it).
`preamble:PATH` prepends an import block when the target file is created; it is refused for an
existing file. `--apply` writes only after the byte proof passes.

Usage: python3 work/tools/extract-declarations.py [--manifest PATH] [--pub-declarations] [--apply]
Exit status is 0 on a successful dry run or apply, 1 on a bad manifest or failed proof, 2 on an
index error.
"""

from __future__ import annotations

import argparse
import hashlib
import pathlib
import sys
from collections import defaultdict
from dataclasses import dataclass

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "lib"))
sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent / "source-ast"))

from repo import REPO_ROOT, anchor  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import (  # noqa: E402
    SourceAstError,
    SourceText,
    innermost_container,
    load_file,
)

DEFAULT_MANIFEST = REPO_ROOT / "work" / "tmp" / "scratch" / "extract-declarations.tsv"


@dataclass(frozen=True)
class Move:
    source: pathlib.Path
    target: pathlib.Path
    start: int
    end: int
    label: str
    unwrap: str | None = None
    preamble: pathlib.Path | None = None
    public_names: tuple[str, ...] = ()


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--manifest", type=pathlib.Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--pub-declarations", action="store_true")
    parser.add_argument("--apply", action="store_true")
    return parser.parse_args(argv)


def line_offsets(raw: bytes) -> list[int]:
    offsets = [0]
    for index, byte in enumerate(raw):
        if byte == 0x0A:
            offsets.append(index + 1)
    return offsets


def attached_comment_start(raw: bytes, declaration_start: int) -> int:
    """Include the comment block directly above a declaration."""
    starts = line_offsets(raw)
    line = max(index for index, offset in enumerate(starts) if offset <= declaration_start)
    earliest = starts[line]
    index = line - 1
    while index >= 0:
        current = raw[starts[index] : starts[index + 1] if index + 1 < len(starts) else len(raw)]
        stripped = current.lstrip()
        if not stripped.strip():
            index -= 1
            continue
        if not stripped.startswith(b"//"):
            break
        earliest = starts[index]
        index -= 1
    return earliest


def parse_manifest(path: pathlib.Path) -> list[str]:
    if not path.is_file():
        raise ValueError(f"manifest not found: {path}")
    rows = []
    for number, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw_line.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split("\t")
        if not 3 <= len(fields) <= 6:
            raise ValueError(
                f"{path}:{number}: expected source<TAB>target<TAB>selector with optional "
                "unwrap and preamble columns"
            )
        values = [field.strip() for field in fields]
        unwrap = None
        preamble = None
        public_names: tuple[str, ...] = ()
        for option in values[3:]:
            if not option:
                continue
            if option.startswith("unwrap:"):
                unwrap = option[len("unwrap:"):]
            elif option.startswith("preamble:"):
                preamble = anchor(option[len("preamble:"):])
            elif option.startswith("pub-names:"):
                public_names = tuple(
                    part for part in option[len("pub-names:"):].split(", ".replace(" ", "")) if part
                )
            else:
                raise ValueError(f"{path}:{number}: unknown option {option!r}")
        rows.append((number, values[0], values[1], values[2], unwrap, preamble, public_names))
    return rows


def declaration_span(path: pathlib.Path, label: str, raw: bytes) -> tuple[int, int]:
    if not label.startswith("decl:"):
        raise ValueError(f"{path}: unsupported selector {label!r}")
    raw_name, separator, offset_text = label[len("decl:"):].partition("@")
    name = raw_name
    wanted_offset = int(offset_text) if separator else None
    try:
        record = load_file(str(path))
    except SourceAstError as error:
        raise ValueError(f"{path}: cannot index file: {error}") from error
    source = SourceText(path, record)
    matches = [
        item
        for item in record["functions"] + record["containers"]
        if item["name"] == name
        and (wanted_offset is None or item["span"]["start"] == wanted_offset)
    ]
    if len(matches) != 1:
        raise ValueError(f"{path}: expected one declaration named {name}, found {len(matches)}")
    item = matches[0]
    if item in record["containers"] and item.get("parent") is not None:
        raise ValueError(f"{path}: {name} is a nested container; move its owner instead")
    if item in record["functions"] and innermost_container(record, item["span"]) is not None:
        raise ValueError(f"{path}: {name} is a method; move its container instead")
    span = item["span"]
    if span["end"] > len(raw):
        raise ValueError(f"{path}: {name} span is outside the file")
    end = span["end"]
    # The index ends a container at its closing brace. The declaration still owns the semicolon
    # that follows it; leaving that byte behind produces `struct { ... }` without `;` in the target.
    if item in record["containers"]:
        probe = end
        while probe < len(raw) and raw[probe] in b" \t\r\n":
            probe += 1
        if probe < len(raw) and raw[probe] == 0x3B:
            end = probe + 1
    line_start = raw.rfind(b"\n", 0, span["start"]) + 1
    prefix = raw[line_start : span["start"]]
    if name.encode() not in prefix and source.slice(span).find(name) < 0:
        raise ValueError(f"{path}: {name} span does not name the declaration")
    # The index starts a container at `struct {`, not at the `const Name = struct {` statement.
    start = line_start if name.encode() in prefix else span["start"]
    return attached_comment_start(raw, start), end


def line_span(label: str, raw: bytes) -> tuple[int, int]:
    if not label.startswith("lines:"):
        raise ValueError(f"unsupported selector {label!r}")
    try:
        first, last = (int(part) for part in label[len("lines:"):].split(":"))
    except ValueError as error:
        raise ValueError(f"bad line selector {label!r}") from error
    starts = line_offsets(raw)
    if not 1 <= first <= last <= len(starts):
        raise ValueError(f"line selector {label!r} outside the file")
    start = starts[first - 1]
    end = starts[last] if last < len(starts) else len(raw)
    return start, end


def make_public(block: bytes, move: Move) -> bytes:
    if move.label.startswith("decl:"):
        name = move.label[len("decl:"):].split("@", 1)[0].encode()
        wanted = (
            b"const " + name + b" ",
            b"const " + name + b" =",
            b"fn " + name + b"(",
        )
    else:
        wanted = ()
    lines = block.splitlines(keepends=True)
    for index, line in enumerate(lines):
        stripped = line.lstrip()
        if stripped.startswith(b"pub ") and (
            stripped.startswith(b"pub const ") or stripped.startswith(b"pub fn ")
        ):
            break
        if any(stripped.startswith(prefix) for prefix in wanted) or (
            not move.label.startswith("decl:") and line.startswith(b"const ") and b" = " in line
        ):
            lines[index] = line[: len(line) - len(stripped)] + b"pub " + stripped
            break
    return b"".join(lines)


def apply_public_names(block: bytes, names: tuple[str, ...]) -> bytes:
    if not names:
        return block
    lines = block.splitlines(keepends=True)
    for index, line in enumerate(lines):
        stripped = line.lstrip()
        for name in sorted(names, key=len, reverse=True):
            encoded = name.encode()
            if stripped.startswith(
                (
                    b"const " + encoded + b" ",
                    b"const " + encoded + b"=",
                    b"const " + encoded + b":",
                    b"fn " + encoded + b"(",
                )
            ):
                lines[index] = line[: len(line) - len(stripped)] + b"pub " + stripped
                break
    return b"".join(lines)


def transform_block(block: bytes, move: Move, pub_declarations: bool) -> bytes:
    if move.unwrap is None:
        result = make_public(block, move) if pub_declarations else block
        return apply_public_names(result, move.public_names)
    lines = block.splitlines(keepends=True)
    name = move.unwrap.encode()
    statement = None
    for index, line in enumerate(lines):
        stripped = line.strip()
        if stripped.startswith((b"const ", b"pub const ")) and b" = struct {" in stripped and name in stripped:
            statement = index
            break
    if statement is None:
        raise ValueError(f"{move.target}: no `const {move.unwrap} = struct {{` to unwrap")
    closing = next(
        (index for index in range(len(lines) - 1, statement, -1) if lines[index].strip() in (b"}", b"};")),
        None,
    )
    if closing is None:
        raise ValueError(f"{move.target}: no closing brace for {move.unwrap}")
    lines[statement] = f"const {move.unwrap} = @This();\n".encode()
    del lines[closing]
    result = b"".join(lines)
    return apply_public_names(result, move.public_names)


def target_bytes(
    target: pathlib.Path,
    selected: list[Move],
    raw_by_path: dict[pathlib.Path, bytes],
    pub_declarations: bool,
) -> bytes:
    existing = target.read_bytes() if target.exists() else b""
    preambles = [move.preamble for move in selected if move.preamble is not None]
    if preambles and existing.strip():
        raise ValueError(f"{target}: preamble refused for a file that already has content")
    if len(set(preambles)) > 1:
        raise ValueError(f"{target}: conflicting preambles")
    unwrapped = [move.unwrap for move in selected if move.unwrap is not None]
    if len(unwrapped) > 1:
        raise ValueError(f"{target}: more than one declaration marked for unwrap")
    blocks = [
        transform_block(raw_by_path[move.source][move.start : move.end], move, pub_declarations)
        for move in selected
    ]
    body = b"\n".join(block.rstrip(b"\n") for block in blocks) + b"\n"
    preamble = preambles[0].read_bytes() if preambles else b""
    return existing + preamble + body


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()[:12]


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        rows = parse_manifest(args.manifest)
    except ValueError as error:
        print(f"extract: {error}", file=sys.stderr)
        return 1
    if not rows:
        print(f"extract: empty manifest {args.manifest}", file=sys.stderr)
        return 1

    raw_by_path: dict[pathlib.Path, bytes] = {}
    moves: list[Move] = []
    try:
        for number, source_name, target_name, selector, unwrap, preamble, public_names in rows:
            source = anchor(source_name)
            target = anchor(target_name)
            raw = raw_by_path.setdefault(source, source.read_bytes())
            if selector.startswith("decl:"):
                start, end = declaration_span(source, selector, raw)
            else:
                start, end = line_span(selector, raw)
            if start >= end:
                raise ValueError(f"{source}:{number}: empty span for {selector}")
            moves.append(Move(source, target, start, end, selector, unwrap, preamble, public_names))
    except (ValueError, OSError) as error:
        print(f"extract: {error}", file=sys.stderr)
        return 1

    by_source: dict[pathlib.Path, list[Move]] = defaultdict(list)
    by_target: dict[pathlib.Path, list[Move]] = defaultdict(list)
    for move in moves:
        by_source[move.source].append(move)
        by_target[move.target].append(move)

    try:
        for source, selected in by_source.items():
            ordered = sorted(selected, key=lambda item: item.start)
            for previous, current in zip(ordered, ordered[1:]):
                if current.start < previous.end:
                    raise ValueError(
                        f"{source}: overlapping spans {previous.label} and {current.label}"
                    )
            raw = raw_by_path[source]
            rebuilt = bytearray()
            cursor = 0
            for move in ordered:
                rebuilt += raw[cursor : move.start]
                rebuilt += raw[move.start : move.end]
                cursor = move.end
            rebuilt += raw[cursor:]
            if bytes(rebuilt) != raw:
                raise ValueError(f"{source}: byte round-trip failed")
    except ValueError as error:
        print(f"extract: {error}", file=sys.stderr)
        return 1

    for source, selected in sorted(by_source.items(), key=lambda item: str(item[0])):
        raw = raw_by_path[source]
        kept = bytearray()
        cursor = 0
        for move in sorted(selected, key=lambda item: item.start):
            kept += raw[cursor : move.start]
            cursor = move.end
        kept += raw[cursor:]
        print(
            f"source {source.relative_to(REPO_ROOT)}: move {len(selected)} block(s), "
            f"keep {len(kept)}/{len(raw)} bytes sha256={digest(bytes(kept))}"
        )

    try:
        output_by_target = {
            target: target_bytes(target, selected, raw_by_path, args.pub_declarations)
            for target, selected in by_target.items()
        }
    except (ValueError, OSError) as error:
        print(f"extract: {error}", file=sys.stderr)
        return 1

    for target, output in sorted(output_by_target.items(), key=lambda item: str(item[0])):
        print(
            f"target {target.relative_to(REPO_ROOT)}: write {len(by_target[target])} block(s), "
            f"{len(output)} bytes sha256={digest(output)}"
        )

    if not args.apply:
        print("extract: dry run; pass --apply to write")
        return 0

    for source, selected in by_source.items():
        raw = raw_by_path[source]
        kept = bytearray()
        cursor = 0
        for move in sorted(selected, key=lambda item: item.start):
            kept += raw[cursor : move.start]
            cursor = move.end
        kept += raw[cursor:]
        source.write_bytes(bytes(kept))
    for target, output in output_by_target.items():
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(output)
    print(f"extract: applied {len(moves)} move(s) from {len(by_source)} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
