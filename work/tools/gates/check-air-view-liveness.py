#!/usr/bin/env python3
"""Report AIR views that outlive an append to the AIR arrays.

`airViewOf` returns an Air struct that holds *pointers* into the per-Sema AIR arrays
(instructions/extra/datas/limbs). Those arrays grow -- and a grow moves them -- whenever the pass
appends an instruction or interns extra payload. A view captured before such an append and read
after it points at freed memory, which is a use-after-free that only shows up when the allocator
decides to move the arrays (one such read crashed the compiler under -OReleaseFast while the same
input compiled fine in Debug).

The checker is deliberately conservative about what counts as a capture but precise about the
verdict: for every `airViewOf(...)` bound to a name it takes the last line inside the enclosing
function that reads through that name, and reports the capture only when an append-shaped call sits
*before* that read. A view whose last read precedes every append is safe even though the function
appends afterwards, which is the common shape here (a view used to decode arguments and then
abandoned while the writer builds the body).

Usage: python3 work/tools/gates/check-air-view-liveness.py [path-to-z_lowering.zig]
Exit status is 0 when nothing is reported, 1 otherwise, 2 on a usage error.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from repo import REPO_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CAPTURE = re.compile(r"^\s*(?:const|var)\s+(\w+)\s*=\s*airViewOf\([^()]*\)\s*;\s*$")
FUNC_START = re.compile(r"^(?:pub\s+)?fn\s+(\w+)\s*\(")
APPEND = re.compile(r"\b(?:writer|sema)\s*\.\s*(append|add|intern|write)\w*\s*\(|\bappendInst\w*\s*\(")


def main(argv: list[str]) -> int:
    path = argv[0] if argv else str(REPO_ROOT / "src/z_lowering.zig")
    if len(argv) > 1:
        print("usage: check-air-view-liveness.py [path-to-z_lowering.zig]", file=sys.stderr)
        return 2
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.readlines()
    except OSError as exc:
        print(f"cannot read {path}: {exc}", file=sys.stderr)
        return 2

    starts = [(i, m.group(1)) for i, line in enumerate(lines) if (m := FUNC_START.match(line))]
    if not starts:
        print(f"no top-level functions found in {path}", file=sys.stderr)
        return 2

    def enclosing(index: int) -> tuple[str, int, int]:
        begin, name = starts[0][0], starts[0][1]
        for start, func in starts:
            if start > index:
                break
            begin, name = start, func
        end = next((start for start, _ in starts if start > begin), len(lines))
        return name, begin, end

    reported = 0
    for index, line in enumerate(lines):
        match = CAPTURE.match(line)
        if match is None:
            continue
        bind = match.group(1)
        name, begin, end = enclosing(index)
        reads = [i for i in range(index + 1, end) if re.search(rf"\b{re.escape(bind)}\s*\.", lines[i])]
        if not reads:
            continue
        last_read = reads[-1]
        appends = [i for i in range(index + 1, end) if APPEND.search(lines[i]) and i < last_read]
        if not appends:
            continue
        reported += 1
        print(f"{path}:{index + 1}: view `{bind}` in {name}() is read at line {last_read + 1} after {len(appends)} append-shaped call(s)")
        for site in appends[:8]:
            print(f"    {path}:{site + 1}: {lines[site].strip()[:96]}")
        if len(appends) > 8:
            print(f"    ... and {len(appends) - 8} more")

    print(f"air view liveness: {reported} view(s) read after an append")
    return 1 if reported else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
