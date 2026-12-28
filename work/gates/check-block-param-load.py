#!/usr/bin/env python3
"""Check materialized block parameters' placements and slot loads.

A source `.block(T)`/`.dbg_inline_block(T)` join becomes a `z_label(T)` defining the block
parameter value and each `z_br` carries the branch argument. The placement event
`block-param-placement` reports every materialized block parameter with runtime bits on bodies
with a suspend point (source joins plus the synthetic loop-switch heads and stack-parameter
merges); suspension-free bodies report neither spill-placement event: `direct` when readers name
the label/SSA value directly, `frame` when a read crosses a suspension and the label spills into a
`FrameSlotSource.block_param` frame slot. `block-param-load` reports the grouped loads for the
frame case, one line per spilled definition. These nine source cases have no synthetic labels, so
their placement totals equal the source joins; `param-stack` pins the synthetic merge totals.

The pre-optimization IR pins the same decisions:
  * a direct case has one LLVM `phi` at the materialized label and no store of that phi into a
    frame field;
  * a frame case stores the phi into its frame field at the label and reads the field through the
    grouped slot loads; the load count and the readers each load serves must match the event;
  * a cleanup body cloned into two arms materializes one block parameter per clone (two phis) with
    no frame slot when every reader is in the same segment.

Usage:
    python3 work/gates/check-block-param-load.py [run-dir]
"""

import dataclasses
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    function_body,
    load_use_count,
)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-block-param-load"


@dataclasses.dataclass(frozen=True)
class Case:
    name: str
    total: int
    direct: int
    frame: int
    direct_bytes: int
    frame_bytes: int
    phis: int
    spilled: int
    loads: int
    readers: int
    anchors: tuple[str, ...]


CASES = (
    Case("zfn-block-param-two-reads", 1, 1, 0, 4, 0, 1, 0, 0, 0, ()),
    Case("zfn-block-param-frame-two-reads", 1, 0, 1, 0, 4, 1, 1, 1, 2, ("body_first",)),
    Case("zfn-block-param-loop", 1, 1, 0, 8, 0, 1, 0, 0, 0, ()),
    Case("zfn-block-param-branch", 1, 1, 0, 8, 0, 1, 0, 0, 0, ()),
    Case("zfn-block-param-branch-frame", 1, 0, 1, 0, 8, 1, 1, 1, 3, ("branch",)),
    Case("zfn-block-param-loop-inner", 1, 1, 0, 8, 0, 1, 0, 0, 0, ()),
    Case("zfn-block-param-sibling-arms", 1, 1, 0, 8, 0, 1, 0, 0, 0, ()),
    Case("cancel-cleanup-block-param-two-reads", 1, 0, 1, 0, 4, 1, 1, 4, 4, ("def_reader",)),
    Case("cancel-cleanup-block-param-inner-delivery", 2, 2, 0, 8, 0, 2, 0, 0, 0, ()),
)

PLACEMENT = re.compile(
    r"block-param-placement: func=\d+ total=(\d+) direct=(\d+) frame=(\d+) "
    r"direct_bytes=(\d+) frame_bytes=(\d+)"
)
LOAD = re.compile(
    r"block-param-load: func=\d+ def=\d+ anchor=\d+ anchor_kind=([a-z_]+) "
    r"readers=(\d+) loads=(\d+)"
)
PHI = re.compile(r"\s*(%[-\w.$]+)\s*=\s*phi\s+(\S+)\s+\[")


def check_log(case: Case, text: str) -> list[str]:
    problems: list[str] = []
    placements = [tuple(map(int, match.groups())) for match in PLACEMENT.finditer(text)]
    if len(placements) != 1:
        return [f"{case.name}: expected one block-param-placement line, found {len(placements)}"]
    total, direct, frame, direct_bytes, frame_bytes = placements[0]
    if (total, direct, frame, direct_bytes, frame_bytes) != (
        case.total,
        case.direct,
        case.frame,
        case.direct_bytes,
        case.frame_bytes,
    ):
        problems.append(
            f"{case.name}: block-param-placement changed: "
            f"total={total} direct={direct} frame={frame} "
            f"direct_bytes={direct_bytes} frame_bytes={frame_bytes}; "
            f"want total={case.total} direct={case.direct} frame={case.frame} "
            f"direct_bytes={case.direct_bytes} frame_bytes={case.frame_bytes}"
        )
    loads = [
        (match.group(1), int(match.group(2)), int(match.group(3)))
        for match in LOAD.finditer(text)
    ]
    load_count = sum(count for _, _, count in loads)
    reader_count = sum(readers for _, readers, _ in loads)
    if load_count != case.loads or reader_count != case.readers:
        problems.append(
            f"{case.name}: block-param-load totals readers={reader_count} loads={load_count}, "
            f"want readers={case.readers} loads={case.loads}"
        )
    anchors = tuple(kind for kind, _, _ in loads)
    if anchors != case.anchors:
        problems.append(f"{case.name}: block-param-load anchors={anchors!r}, want {case.anchors!r}")
    return problems


def slot_loads(body: str) -> tuple[int, list[str], list[str]]:
    """(phi count, spilled phi result/pointer pairs, slot load lines)."""
    lines = body.splitlines()
    phis: list[tuple[str, str]] = []
    for line in lines:
        match = PHI.match(line)
        if match is not None:
            phis.append((match.group(1), match.group(2)))
    spilled: list[tuple[str, str]] = []
    for result, ty in phis:
        store = re.compile(
            r"\s*store\s+" + re.escape(ty) + r"\s+" + re.escape(result) + r",\s*ptr\s+(%[-\w.$]+)"
        )
        for line in lines:
            match = store.match(line)
            if match is not None:
                spilled.append((result, match.group(1)))
    loads: list[str] = []
    for _, ptr in spilled:
        load = re.compile(r"\s*(%[-\w.$]+)\s*=\s*load\s+\S+,\s*ptr\s+" + re.escape(ptr) + r"\b")
        for line in lines:
            if load.match(line):
                loads.append(line)
    return len(phis), spilled, loads


def check_ir(case: Case, run: Pins) -> list[str]:
    ir_path = run.run_dir / f"t_{case.name}.pre.ll"
    if not ir_path.is_file():
        return [f"{case.name}: missing pre-optimization module {ir_path}"]
    body = function_body(ir_path.read_text(errors="replace"), f"{case.name}.worker")
    if body is None:
        return [f"{case.name}: missing worker symbol {case.name}.worker"]
    phis, spilled, loads = slot_loads(body)
    problems: list[str] = []
    if phis != case.phis:
        problems.append(f"{case.name}: expected {case.phis} block-param phi(s), found {phis}")
    if len(spilled) != case.spilled:
        problems.append(f"{case.name}: expected {case.spilled} spilled block-param phi(s), found {len(spilled)}")
    if len(loads) != case.loads:
        problems.append(f"{case.name}: block-param slot carries {len(loads)} loads, expected {case.loads}")
    readers = sum(load_use_count(body, line) for line in loads)
    if readers != case.readers:
        problems.append(f"{case.name}: block-param slot loads serve {readers} readers, expected {case.readers}")
    return problems


def main() -> int:
    if len(sys.argv) > 1:
        run = Pins(run_dir=Path(sys.argv[1]), rc=0, output="")
    else:
        run = run_pins(
            tuple(case.name for case in CASES),
            RUN_ROOT,
            exact=True,
            extra_env={"ZIG_CO_IR": "pre"},
        )
        run.require_pass()
    problems: list[str] = []
    for case in CASES:
        text = run.text(case.name)
        log_problems = check_log(case, text)
        problems += log_problems
        if not log_problems:
            problems += check_ir(case, run)
    if problems:
        print("\n".join(problems))
        return 1
    print(f"block-param-load: {len(CASES)} cases, placements and slot loads match the pre-opt IR")
    return 0


if __name__ == "__main__":
    sys.exit(main())
