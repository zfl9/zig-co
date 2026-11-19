#!/usr/bin/env python3
"""Turn a line-range split plan into a declaration manifest and generated file preambles.

The plan is the only hand-authored description of the split. Every declaration name, byte span,
dependency alias, navigation map and banner comes from the source index, so the resulting manifest
can be reviewed as data rather than reconstructed from memory.

Plan rows are tab-separated:

    target-file<TAB>start-line<TAB>end-line<TAB>banner-name<TAB>primary-type

`primary-type` is optional; when present the matching top-level container is unwrapped into a
file-root type. The tool writes a manifest for `extract-declarations.py`, a preamble per target and
a replacement facade under an output directory. It never touches the source tree.

Usage:
    python3 work/tools/plan-lowering-split.py [--plan PATH] [--out DIR]
"""

from __future__ import annotations

import argparse
import importlib.util
import pathlib
import re
import sys
from dataclasses import dataclass, replace

sys.dont_write_bytecode = True

TOOL_DIR = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(TOOL_DIR / "lib"))
sys.path.insert(0, str(TOOL_DIR / "source-ast"))

from repo import REPO_ROOT, anchor  # noqa: E402 (sibling helper, located by its own marker)
from strip_comments import strip_comments  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import (  # noqa: E402
    SourceText,
    innermost_container,
    load_file,
)

DEFAULT_PLAN = REPO_ROOT / "work" / "tmp" / "scratch" / "lowering-split-plan.tsv"
DEFAULT_OUT = REPO_ROOT / "work" / "tmp" / "scratch" / "lowering-split"
SOURCE_NAME = "src/z_lowering.zig"

# Load the extractor's byte-span helper without duplicating its attachment rule.
_extractor_path = TOOL_DIR / "extract-declarations.py"
_extractor_spec = importlib.util.spec_from_file_location("extract_declarations", _extractor_path)
if _extractor_spec is None or _extractor_spec.loader is None:
    raise RuntimeError(f"cannot load {_extractor_path}")
extractor = importlib.util.module_from_spec(_extractor_spec)
sys.modules["extract_declarations"] = extractor
_extractor_spec.loader.exec_module(extractor)

BASE_IMPORT_NAMES = {"std", "Air", "InternPool", "Sema", "Type", "Zcu"}
BASE_IMPORTS = (
    'const std = @import("std");',
    'const Air = @import("../Air.zig");',
    'const InternPool = @import("../InternPool.zig");',
    'const Sema = @import("../Sema.zig");',
    'const Type = @import("../Type.zig");',
    'const Zcu = @import("../Zcu.zig");',
)


@dataclass(frozen=True)
class Segment:
    target: str
    start: int
    end: int
    banner: str
    primary: str


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--plan", type=pathlib.Path, default=DEFAULT_PLAN)
    parser.add_argument("--out", type=pathlib.Path, default=DEFAULT_OUT)
    return parser.parse_args(argv)


def read_plan(path: pathlib.Path) -> list[Segment]:
    segments = []
    for number, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw_line.rstrip("\r\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        fields = [field.strip() for field in line.split("\t")]
        if len(fields) != 5:
            raise ValueError(f"{path}:{number}: expected five tab-separated fields")
        target, start, end, banner, primary = fields
        segments.append(Segment(target, int(start), int(end), banner, primary))
    seen: set[str] = set()
    for segment in segments:
        if segment.target in seen:
            raise ValueError(f"duplicate target {segment.target}")
        seen.add(segment.target)
    banners = [segment.banner for segment in segments]
    if len(banners) != len(set(banners)):
        raise ValueError("banner names must be unique")
    return segments


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        segments = read_plan(args.plan)
        source = anchor(SOURCE_NAME)
        raw = source.read_bytes()
        record = load_file(str(source))
        text = SourceText(source, record)
    except (ValueError, OSError, Exception) as error:  # the bridge raises its own error type
        print(f"plan: {error}", file=sys.stderr)
        return 2

    starts = [0]
    for index, byte in enumerate(raw):
        if byte == 0x0A:
            starts.append(index + 1)

    def register_column_zero_consts(segment: Segment, first: int, last: int) -> None:
        # The index publishes containers and functions, not aliases such as `debugAssert`. They are
        # still top-level declarations other files can reference, so they join the dependency graph.
        for index in range(first - 1, last):
            offset = starts[index]
            line = raw[offset : starts[index + 1] if index + 1 < len(starts) else len(raw)]
            match = re.match(rb"^const ([A-Za-z_][A-Za-z0-9_]*) = ", line)
            if match:
                name = match.group(1).decode()
                owner.setdefault(name, segment.target)
                local_names[segment.target].add(name)

    def test_block_ranges() -> list[tuple[int, int]]:
        # The index does not publish `test` blocks, so their local helpers look top level to it.
        # A test starts on a column-zero `test "` and ends at the next column-zero closing brace;
        # those helpers must move with the test body as raw lines, not receive `pub` or an alias.
        ranges = []
        for index, offset in enumerate(starts):
            line = raw[offset : starts[index + 1] if index + 1 < len(starts) else len(raw)]
            if not line.startswith(b'test "'):
                continue
            for closing in range(index + 1, len(starts)):
                candidate = raw[starts[closing] : starts[closing + 1] if closing + 1 < len(starts) else len(raw)]
                if candidate.startswith(b"}"):
                    ranges.append((offset, starts[closing + 1] if closing + 1 < len(starts) else len(raw)))
                    break
        return ranges

    def line_range(segment: Segment) -> tuple[int, int]:
        begin = starts[segment.start - 1]
        stop = starts[segment.end] if segment.end < len(starts) else len(raw)
        return begin, stop

    tests = test_block_ranges()
    candidates: list[tuple[str, dict, int, int, int]] = []
    for key in ("containers", "functions"):
        for item in record[key]:
            span = item["span"]
            if any(start <= span["start"] < stop for start, stop in tests):
                continue
            if key == "containers":
                if item.get("parent") is not None:
                    continue
            elif innermost_container(record, span) is not None:
                continue
            candidates.append(
                (
                    item["name"],
                    item,
                    span["start"],
                    span["end"],
                    extractor.attached_comment_start(raw, span["start"]),
                )
            )
    # A function can hold nested functions that the index still reports as top level (a generic
    # function returning a `type`, and `OperandWalker`). Only the outermost declaration is a movable unit.
    top_level = [
        item
        for item in candidates
        if not any(
            other is not item and other[2] <= item[2] and item[3] <= other[3]
            for other in candidates
        )
    ]
    top_level.sort(key=lambda item: item[2])

    # A declaration's doc comment belongs to that declaration. When a hand-picked segment boundary
    # cuts through a comment block, move the boundary to the comment's first line; otherwise the doc
    # comment lands in one file and the type it documents in another.
    segments = list(segments)
    for _name, _item, span_start, _span_end, comment_start in top_level:
        start_line = text.line_of(span_start)
        comment_line = text.line_of(comment_start)
        if comment_line >= start_line:
            continue
        index = next(
            (i for i, segment in enumerate(segments) if segment.start <= start_line <= segment.end),
            None,
        )
        if index is None or index == 0 or comment_line >= segments[index].start:
            continue
        previous = segments[index - 1]
        segments[index - 1] = replace(previous, end=comment_line - 1)
        segments[index] = replace(segments[index], start=comment_line)

    def nested_public_names(root: dict) -> set[str]:
        # Container parents and `members` give the declared surface of a type. A generic function
        # returning `type` adds one more case: its own nested methods belong to the anonymous struct
        # it returns (`OperandWalker`). Local structs inside ordinary functions are not part
        # of that surface and must stay private.
        family = {root["id"]}
        names: set[str] = set()
        changed = True
        while changed:
            changed = False
            for container in record["containers"]:
                if container["id"] in family or container.get("parent") not in family:
                    continue
                family.add(container["id"])
                names.add(container["name"])
                changed = True
        for function in record["functions"]:
            enclosing = innermost_container(record, function["span"])
            if enclosing is not None and enclosing["id"] in family:
                names.add(function["name"])
        for function in record["functions"]:
            return_span = function.get("return_type_span")
            if function["id"] not in family or return_span is None:
                continue
            if text.slice(return_span).strip() != "type":
                continue
            for nested in record["functions"]:
                if nested is function:
                    continue
                if (
                    function["span"]["start"] <= nested["span"]["start"]
                    and nested["span"]["end"] <= function["span"]["end"]
                ):
                    names.add(nested["name"])
            for nested in record["containers"]:
                if (
                    function["span"]["start"] <= nested["span"]["start"]
                    and nested["span"]["end"] <= function["span"]["end"]
                ):
                    family.add(nested["id"])
                    names.add(nested["name"])
        names.update(
            member["name"] for member in record["members"] if member.get("container_id") in family
        )
        return names

    declaration_records = record["containers"] + record["functions"]
    public_by_offset = {
        item[2]: nested_public_names(item[1])
        for item in top_level
        if item[1] in declaration_records
    }
    public_by_target: dict[str, set[str]] = {segment.target: set() for segment in segments}
    for name, item, start, _end, _comment in top_level:
        if item in declaration_records:
            public_by_target[next(s.target for s in segments if s.start <= text.line_of(start) <= s.end)].update(
                public_by_offset[start]
            )
    owner: dict[str, str] = {}
    local_names: dict[str, set[str]] = {segment.target: set() for segment in segments}
    rows: list[tuple[int, str, str, str, str, str]] = []
    moved_spans: dict[str, list[tuple[int, int]]] = {segment.target: [] for segment in segments}

    for segment in segments:
        begin, stop = line_range(segment)
        selected = [item for item in top_level if begin <= item[2] < stop]
        covered: list[tuple[int, int]] = []
        for name, item, decl_start, end, comment_start in selected:
            covered.append((comment_start, end))
            owner.setdefault(name, segment.target)
            local_names[segment.target].add(name)
            unwrap = f"unwrap:{name}" if segment.primary == name else ""
            names = ",".join(sorted(public_by_offset.get(decl_start, ())))
            preamble = f"preamble:{args.out / 'preamble' / (pathlib.Path(segment.target).stem + '.zig')}"
            rows.append(
                (
                    comment_start,
                    SOURCE_NAME,
                    f"src/z_lowering/{segment.target}",
                    f"decl:{name}@{decl_start}",
                    unwrap,
                    preamble,
                    names,
                )
            )
            moved_spans[segment.target].append((comment_start, end))

        # Anything the index does not publish (tests, comptime blocks, aliases, prose) moves by exact
        # line range. Section banners are regenerated in the preamble and must not be carried over.
        cursor = begin
        for comment_start, end in sorted(covered):
            if comment_start > cursor:
                moved_spans[segment.target].append((cursor, comment_start))
            cursor = max(cursor, end)
        if cursor < stop:
            moved_spans[segment.target].append((cursor, stop))

        for gap_start, gap_end in moved_spans[segment.target][len(selected):]:
            first = None
            last = None
            for index in range(len(starts)):
                offset = starts[index]
                if offset < gap_start or offset >= gap_end:
                    continue
                line = raw[offset : starts[index + 1] if index + 1 < len(starts) else len(raw)]
                stripped = line.strip()
                is_banner = stripped.startswith(b"// ==== ") and stripped.endswith(b" ====")
                if not stripped or is_banner:
                    if first is not None:
                        register_column_zero_consts(segment, first + 1, last + 1)
                        rows.append(
                            (
                                starts[first],
                                SOURCE_NAME,
                                f"src/z_lowering/{segment.target}",
                                f"lines:{first + 1}:{last + 1}",
                                "",
                                f"preamble:{args.out / 'preamble' / (pathlib.Path(segment.target).stem + '.zig')}",
                                tuple(),
                            )
                        )
                        first = None
                        last = None
                    continue
                if first is None:
                    first = index
                last = index
            if first is not None:
                register_column_zero_consts(segment, first + 1, last + 1)
                rows.append(
                    (
                        starts[first],
                        SOURCE_NAME,
                        f"src/z_lowering/{segment.target}",
                        f"lines:{first + 1}:{last + 1}",
                        "",
                        f"preamble:{args.out / 'preamble' / (pathlib.Path(segment.target).stem + '.zig')}",
                        tuple(),
                    )
                )

    rows.sort(key=lambda row: row[0])
    manifest = args.out / "manifest.tsv"
    manifest.parent.mkdir(parents=True, exist_ok=True)
    with manifest.open("w", encoding="utf-8") as handle:
        for _, source_name, target, selector, unwrap, preamble, public_names in rows:
            fields = [source_name, target, selector]
            if unwrap:
                fields.append(unwrap)
            if preamble:
                fields.append(preamble)
            if public_names:
                fields.append(f"pub-names:{public_names}")
            handle.write("\t".join(fields) + "\n")

    preamble_dir = args.out / "preamble"
    preamble_dir.mkdir(parents=True, exist_ok=True)
    words = re.compile(rb"[A-Za-z_][A-Za-z0-9_]*")
    for segment in segments:
        body = b"".join(raw[start:end] for start, end in moved_spans[segment.target])
        clean = strip_comments(body.decode("utf-8", errors="replace")).encode("utf-8")
        referenced = {match.group().decode() for match in words.finditer(clean)}
        declared = {
            match.group(1).decode()
            for match in re.finditer(
                rb"(?m)^[ \t]*(?:pub[ \t]+)?(?:const|fn)[ \t]+([A-Za-z_][A-Za-z0-9_]*)\b", clean
            )
        }
        aliases = sorted(
            name
            for name in referenced
            if name in owner
            and name not in BASE_IMPORT_NAMES
            and owner[name] != segment.target
            and name not in local_names[segment.target]
            and name not in declared
        )
        lines = [f"//! {segment.banner} in the lowering pass.", ""]
        lines.append("// Navigation map (file order; every section banner repeats the name below).")
        lines.append(f"//   {segment.banner}")
        lines.append(f"// ==== {segment.banner} ====")
        lines.extend(BASE_IMPORTS)
        if aliases:
            lines.append("")
        for name in aliases:
            module = pathlib.Path(owner[name]).stem
            lines.append(f'const {name} = @import("./{module}.zig").{name};')
        lines.append("")
        (preamble_dir / (pathlib.Path(segment.target).stem + ".zig")).write_text(
            "\n".join(lines), encoding="utf-8"
        )

    facade_lines = [
        "//! z-dialect lowering pass.",
        "//!",
        "//! Responsibility: Sema emits only z instructions (`z_yield`/`z_call`/`z_spawn`/`z_resume`/",
        "//! `z_cancel`/`z_task`); frame layout and AIR rewriting are fully self-closed inside this pass,",
        "//! finally producing AIR that codegen can consume directly.",
        "//!",
        "//! Hook point: end of `PerThread.analyzeFnBodyInner` (Sema alive, AIR finalized, Liveness not started).",
        "//! Ordering contract: the pass runs before Liveness/Legalize/all backends and must",
        "//! unconditionally expand every z instruction.",
        "",
    ]
    for segment in segments:
        alias = re.sub(r"[^A-Za-z0-9_]", "_", pathlib.Path(segment.target).stem).lower()
        facade_lines.append(f'const imported_{alias} = @import("z_lowering/{segment.target}");')
    facade_lines.extend(
        [
            "",
            "pub const lowerFnBody = @import(\"z_lowering/Pass.zig\").lowerFnBody;",
        ]
    )
    (args.out / "facade.zig").write_text("\n".join(facade_lines), encoding="utf-8")

    print(f"plan: {len(rows)} manifest row(s), {len(segments)} target file(s)")
    print("plan: adjusted boundaries: " + ", ".join(f"{s.target}={s.start}-{s.end}" for s in segments))
    for segment in segments:
        count = sum(1 for row in rows if row[2] == f"src/z_lowering/{segment.target}")
        print(f"  {segment.target:24} {count:3} block(s)  banner={segment.banner}")
    print(f"plan: manifest={manifest}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
