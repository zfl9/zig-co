#!/usr/bin/env python3
"""Report AIR views that outlive an append to the AIR arrays.

`airOf` returns an Air struct that holds *pointers* into the per-Sema AIR arrays
(instructions/extra/datas/limbs). Those arrays grow -- and a grow moves them -- whenever the pass
appends an instruction or interns extra payload. A view captured before such an append and read
after it points at freed memory, which is a use-after-free that only shows up when the allocator
decides to move the arrays (one such read crashed the compiler under -OReleaseFast while the same
input compiled fine in Debug). `airOf` is private to `AirView`; the public wrappers take a fresh
view inside the call, so a held view can only appear inside that file.

The checker is deliberately conservative about what counts as a capture but precise about the
verdict: for every `airOf(...)` bound to a name it takes the last line inside the enclosing
function that reads through that name, and reports the capture only when an append-shaped call sits
*before* that read. A view whose last read precedes every append is safe even though the function
appends afterwards, which is the common shape here (a view used to decode arguments and then
abandoned while the writer builds the body).

Scopes come from the source index, not from indentation. The pass writes most of its code as methods
of a namespace struct, and a rule anchored at column 0 sees only the free functions: measured on
z_lowering.zig, one such rule attributed 18 of the 52 captures to the free function that encloses
the namespace instead of the method holding the capture, and the enclosing function's span is what
decides which appends count. A capture reported against the wrong scope is reported against the
wrong set of appends, in both directions.

Spans are byte offsets and the merged source is decoded text, so the body text is taken with
`SourceText.slice`; slicing the decoded text with a byte offset starts one character late per
non-ASCII character before the capture. Every printed line is mapped back through the merged
source's byte origins, including the read's line, so a finding names the line a reader can open.

Usage: python3 work/gates/check-air-view-liveness.py [path-to-z_lowering.zig]
Exit status is 0 when nothing is reported, 1 otherwise, 2 on a usage error.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "source-ast"))

import lowering_sources  # noqa: E402 (sibling helper, located by its own marker)
from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)
from zig_source_ast_client import SourceAstError  # noqa: E402

CAPTURE = re.compile(r"^\s*(?:const|var)\s+(\w+)\s*=\s*(?:AirView\.)?airOf\([^()]*\)\s*;\s*$")
APPEND = re.compile(r"\b(?:writer|sema)\s*\.\s*(append|add|intern|write)\w*\s*\(|\bappendInst\w*\s*\(")


def main(argv: list[str]) -> int:
    path = argv[0] if argv else str(REPO_ROOT / "src/z_lowering.zig")
    if len(argv) > 1:
        print("usage: check-air-view-liveness.py [path-to-z_lowering.zig]", file=sys.stderr)
        return 2
    try:
        source_set = lowering_sources.load(path)
    except SourceAstError as error:
        print(f"cannot index {path}: {error}", file=sys.stderr)
        return 2
    record = source_set.record
    source = source_set.source
    if not record["functions"]:
        print(f"no functions found in {path}", file=sys.stderr)
        return 2

    lines = source.text.splitlines()
    starts = line_starts(lines)
    reported = 0
    for index, line in enumerate(lines):
        match = CAPTURE.match(line)
        if match is None:
            continue
        bind = match.group(1)
        offset = starts[index + 1]
        enclosing = innermost_function(record, offset)
        if enclosing is None:
            continue
        name = enclosing["name"]
        end = enclosing["body_span"]["end"]
        # The capture itself is the first line; a read is any line after it that dereferences the
        # name, and an append is one that grows the arrays. Both are read as line text inside the
        # declaring function's body span, which is what bounds the scan. The span is sliced in
        # bytes: the decoded text would start a character late per non-ASCII character before it.
        body_lines = source.slice({"start": offset, "end": end}).splitlines()
        reads = [i for i, text in enumerate(body_lines, start=index + 1)
                 if re.search(rf"\b{re.escape(bind)}\s*\.", text)]
        if not reads:
            continue
        last_read = reads[-1]
        appends = [i for i, text in enumerate(body_lines, start=index + 1)
                   if APPEND.search(text) and i < last_read]
        if not appends:
            continue
        reported += 1
        # All three line numbers go through the merged byte origins. `last_read` is a merged line
        # index, not a file line; printing it raw would point a reader at a line no file holds.
        origin_path, origin_line = source_set.origin(starts[index])
        _, read_line = source_set.origin(starts[last_read])
        print(f"{origin_path}:{origin_line}: view `{bind}` in {name}() is read at line {read_line} "
              f"after {len(appends)} append-shaped call(s)")
        for site in appends[:8]:
            site_path, site_line = source_set.origin(starts[site])
            print(f"    {site_path}:{site_line}: {lines[site].strip()[:96]}")
        if len(appends) > 8:
            print(f"    ... and {len(appends) - 8} more")

    print(f"air view liveness: {reported} view(s) read after an append")
    return 1 if reported else 0


def line_starts(lines: list[str]) -> list[int]:
    """Return the merged byte offset of each line's start, plus one past the last line."""
    starts = [0]
    for line in lines:
        starts.append(starts[-1] + len(line.encode("utf-8")) + 1)
    return starts


def innermost_function(record: dict, offset: int) -> dict | None:
    """Return the innermost function whose body holds this byte offset.

    Innermost, not nearest-preceding: the pass nests its methods inside a namespace struct and
    declares locals inside functions, so two declarations can start before one offset. The smallest
    enclosing body span is the scope the offset actually runs in.
    """
    best = None
    for function in record["functions"]:
        span = function["body_span"]
        if span["start"] <= offset < span["end"]:
            if best is None or (span["end"] - span["start"]) < (
                best["body_span"]["end"] - best["body_span"]["start"]
            ):
                best = function
    return best


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
