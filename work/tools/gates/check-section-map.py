#!/usr/bin/env python3
"""Keep each pass file's navigation map in step with its section banners.

The map is prose, so it drifts silently when a section is renamed, split or deleted. A file that
starts a section lists its banners in its header; a continuation file carries no banner and no map.
This gate checks each file on its own and then requires banner names to be unique across the pass,
so a section cannot be referenced by two files. It accepts `--file` naming a facade, which lets the
teeth sweep doctor a copied pass tree.

Which section holds a declaration is read from the source index, not from indentation. The header
and the banners themselves are text, which is what they are: the scan ends where code begins rather
than at a fixed line count, so adding prose to a header cannot truncate the map.
"""

from __future__ import annotations

import argparse
import pathlib
import sys

sys.dont_write_bytecode = True

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1] / "lib"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError  # noqa: E402

MAP_PREFIX = "//   "
BANNER_PREFIX = "// ==== "
BANNER_SUFFIX = " ===="


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument("--file", type=pathlib.Path, default=REPO_ROOT / "src/z_lowering.zig")
    return parser.parse_args(argv)


def line_offsets(raw: bytes) -> list[int]:
    """Return the byte offset of each line, so a banner has an exact byte position."""
    offsets = [0]
    for index, byte in enumerate(raw):
        if byte == 0x0A:
            offsets.append(index + 1)
    return offsets


def read_file(
    path: pathlib.Path, problems: list[str], source_set: lowering_sources.LoweringSourceSet
) -> tuple[list[str], list[tuple[str, int, int]]]:
    raw = path.read_bytes()
    text = raw.decode("utf-8")
    lines = text.splitlines()
    starts = line_offsets(raw)
    if len(starts) < len(lines):
        starts = starts[: len(lines)]

    header_end = next(
        (index for index, line in enumerate(lines) if line.strip() and not line.lstrip().startswith("//")),
        len(lines),
    )
    names = [line[len(MAP_PREFIX):] for line in lines[:header_end] if line.startswith(MAP_PREFIX) and line[len(MAP_PREFIX):]]
    banners = []
    banner_lines = [
        (line[len(BANNER_PREFIX): -len(BANNER_SUFFIX)], index)
        for index, line in enumerate(lines)
        if line.startswith(BANNER_PREFIX) and line.endswith(BANNER_SUFFIX)
    ]
    for position, (name, index) in enumerate(banner_lines):
        stop_line = banner_lines[position + 1][1] if position + 1 < len(banner_lines) else len(starts)
        stop = starts[stop_line] if stop_line < len(starts) else len(raw)
        banners.append(
            (name, source_set.offset_of(path, starts[index]), source_set.offset_of(path, stop))
        )

    if len(names) != len(banners):
        problems.append(
            f"{path.name}: the map lists {len(names)} section(s) but the file has "
            f"{len(banners)} banner(s)"
        )
    for position in range(min(len(names), len(banners))):
        if names[position] != banners[position][0]:
            problems.append(
                f"{path.name}: entry {position + 1} disagrees: map says '{names[position]}', "
                f"banner says '{banners[position][0]}'"
            )
            break
    return names, banners


def declaration_offsets(record: dict) -> list[int]:
    offsets = []
    for key in ("functions", "containers", "members", "fields"):
        for item in record.get(key, ()):
            span = item.get("span")
            if isinstance(span, dict) and "start" in span:
                offsets.append(span["start"])
    return offsets


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    try:
        source_set = lowering_sources.load(args.file)
    except SourceAstError as error:
        print(f"section map: cannot run -- {error}", file=sys.stderr)
        return 2

    problems: list[str] = []
    sections: list[tuple[pathlib.Path, str]] = []
    all_offsets = declaration_offsets(source_set.record)
    for path in lowering_sources.pass_paths(args.file):
        names, banners = read_file(path, problems, source_set)
        for name in names:
            sections.append((path, name))
        for name, start, stop in banners:
            if not any(
                start <= offset < stop and source_set.origin(offset)[0] == path
                for offset in all_offsets
            ):
                problems.append(f"{path.name}: section '{name}' holds no declaration")

    seen: dict[str, pathlib.Path] = {}
    for path, name in sections:
        if name in seen:
            problems.append(f"duplicate section name: {name} ({seen[name].name} and {path.name})")
        else:
            seen[name] = path

    for problem in problems:
        print(f"section map: FAIL -- {problem}", file=sys.stderr)
    if problems:
        print(f"section map: FAIL ({len(problems)} problem(s))", file=sys.stderr)
        return 1
    print(f"section map: OK  sections={len(seen)} files={len(lowering_sources.pass_paths(args.file))}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
