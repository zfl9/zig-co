#!/usr/bin/env python3
"""Check where the lowering places a register value's frame-slot load.

A register value separated from a read by a suspension is stored in a frame slot at its definition
and loaded back through grouped readers: the earliest anchor that reaches the group, a cycle
container's preheader when the body repeats within one drive, or one load per reader. Readers in a
cancel cleanup use ordinary grouping. An anchor must follow the definition's store, and no
suspension may separate it from any reader it serves.

The gate reads the pre-optimization IR and `register-value-load` count lines of the pins, finds slot
fields structurally, compares load counts, and requires every load result to be read.

Usage:
    python3 work/gates/check-register-value-load.py [run-dir]
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    cancel_guard_targets,
    field_access,
    load_use_count,
    reachable_blocks,
)
from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-register-value-load"
# case, expected (readers, loads) per register-value-load line, the anchor kinds those lines may name,
# and the expected placement of the frame load. A case with more than one definition names the kinds
# it must stay within; the per-line pin is the (readers, loads) pair, which is what grouping changes.
CASES = (
    ("zfn-register-value-load-body-first", ((2, 1),), {"body_first"}, "reader"),
    ("zfn-register-value-load-yield-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-register-value-load-zcall-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-register-value-load-if-arms", ((2, 2),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-loop-body", ((2, 1),), {"cycle_container"}, "preheader"),
    ("zfn-register-value-load-loop-arms", ((2, 1),), {"cycle_container"}, "preheader"),
    ("zfn-register-value-load-container-def", ((1, 1),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-root-in-loop", ((1, 1),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-branch-merge", ((2, 1),), {"branch"}, "branch"),
    ("cancel-cleanup-spill-arm-reads", ((4, 4),), {"def_reader"}, ""),
)
ANCHOR_KINDS = {"def_reader", "continuation", "body_first", "cycle_container", "branch"}
EVENT = re.compile(
    r"register-value-load: func=\d+ def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) readers=(\d+) loads=(\d+)"
)
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def load_result_is_read(body: str, result: str) -> bool:
    """Whether some other instruction in the body names the value this load defines."""
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return len(re.findall(pattern, body)) > 1


def block_bounds(lines: list[str]) -> dict[str, tuple[int, int]]:
    starts: list[tuple[str, int]] = []
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            starts.append((label.group(1), index))
    bounds: dict[str, tuple[int, int]] = {}
    for position, (name, start) in enumerate(starts):
        end = starts[position + 1][1] if position + 1 < len(starts) else len(lines)
        bounds[name] = (start, end)
    return bounds


def block_of_line(lines: list[str], line_index: int) -> str:
    block = "?"
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
        if index == line_index:
            return block
    return block


def back_edge_targets(body: str) -> set[str]:
    """The blocks some later block branches back to: a loop's head."""
    lines = body.splitlines()
    bounds = block_bounds(lines)
    targets: set[str] = set()
    for name, (start, end) in bounds.items():
        for line in lines[start:end]:
            if re.search(r"\bbr\b", line) is None:
                continue
            for target in BRANCH_TARGET.findall(line):
                if target in bounds and bounds[target][0] < start:
                    targets.add(target)
    return targets


def is_preheader(body: str, block: str) -> bool:
    """Whether the block branches into a loop head: the load runs once per entry, not per iteration."""
    lines = body.splitlines()
    bounds = block_bounds(lines)
    if block not in bounds:
        return False
    start, end = bounds[block]
    heads = back_edge_targets(body)
    for line in lines[start:end]:
        if re.search(r"\bbr\b", line) is None:
            continue
        if heads & set(BRANCH_TARGET.findall(line)):
            return True
    return False


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-register-value-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
    else:
        pins = run_pins(tuple(case for case, _, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run_dir = pins.run_dir
    for case, expected, anchor_kinds, placement in CASES:
        ir_path = run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing {ir_path}: the engine kept no module for {case}")
        log_path = run_dir / f"t_{case}.c.log"
        if not log_path.is_file():
            sys.exit(f"missing {log_path}: the engine kept no compile log for {case}")
        ir = ir_path.read_text(errors="replace")
        log = log_path.read_text(errors="replace")
        symbol = f"{case}.worker"
        body = function_body(ir, symbol)
        if body is None:
            sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")

        events = list(EVENT.finditer(log))
        if len(events) != len(expected):
            sys.exit(
                f"{case}: {len(events)} register-value-load line(s), expected {len(expected)}: "
                "a definition stopped taking a slot, or a helper zfn started spilling"
            )
        got = sorted((int(event.group(4)), int(event.group(5))) for event in events)
        if got != sorted(expected):
            sys.exit(f"{case}: frame-slot load (readers, loads) lines {got}, expected {sorted(expected)}")
        for event in events:
            kind = event.group(3)
            if kind not in ANCHOR_KINDS:
                sys.exit(f"{case}: {event.group(0)}: `{kind}` is not in the anchor-kind closed set")
            if kind not in anchor_kinds:
                sys.exit(f"{case}: anchor_kind={kind}, expected one of {sorted(anchor_kinds)}: {event.group(0)}")
            readers, loads = int(event.group(4)), int(event.group(5))
            if loads < 1 or loads > readers:
                sys.exit(f"{case}: {event.group(0)}: loads must be between 1 and readers")
            # The position guard, in the one coordinate both fields are printed in: a definition laid
            # down after its anchor has not written the slot yet when the load runs. For a container
            # anchor this is exactly "the definition is outside the container", because a container's
            # index precedes every instruction of its body.
            if int(event.group(2)) <= int(event.group(1)):
                sys.exit(
                    f"{case}: {event.group(0)}: the anchor is not behind the definition's store, so the "
                    "load can read a slot the definition has not filled yet"
                )

        fields = field_access(body)
        candidates = {
            field: access for field, access in fields.items() if len(access[0]) == 1 and len(access[1]) > 0
        }
        if len(candidates) != len(expected):
            sys.exit(
                f"{case}: {len(candidates)} frame field(s) are stored once and loaded, expected "
                f"{len(expected)}: {sorted(candidates)}: every frame-slot load line needs exactly one slot"
            )
        counts = sorted(len(access[1]) for access in candidates.values())
        if counts != sorted(loads for _, loads in expected):
            sys.exit(
                f"{case}: the IR loads the spill slot(s) {counts} time(s), the log says "
                f"{sorted(loads for _, loads in expected)}: the count line and the body disagree"
            )
        for field in sorted(candidates):
            stores, loads = candidates[field]
            for result, _ in loads:
                if not load_result_is_read(body, result):
                    sys.exit(
                        f"{case}: {result} in field {field}: the load is read by nothing, so the reader "
                        "it was hung for was re-pointed by an earlier rewrite"
                    )
        loads_of_first = sorted(candidates)[0]
        blocks = sorted(
            {block_of_line(body.splitlines(), line_index) for _, line_index in fields[loads_of_first][1]}
        )
        preheader = is_preheader(body, blocks[0]) if len(blocks) == 1 else False
        shape = ",".join(f"{field}:{len(candidates[field][1])}" for field in sorted(candidates))
        print(f"{case}: slot_loads={shape} blocks={','.join(blocks)} anchor_kinds={sorted(anchor_kinds)}")
        if placement == "preheader" and not preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is not a loop preheader")
        if placement == "reader" and preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is a loop preheader, expected a reader position")
        if placement == "branch":
            # One reader inside an `if` arm and one behind the join. The arm body is not
            # single-entry, so the arm reader does not dominate the join reader and the two open
            # groups of their own; the branch instruction in front of both arms is the anchor they
            # share. The load has to stand in the block the branch itself ends, and its readers have
            # to be on both sides of it: an arm reader and a reader behind the join.
            if len(candidates) != 1:
                sys.exit(f"{case}: the branch case stores one slot, found {len(candidates)}")
            loads = candidates[sorted(candidates)[0]][1]
            if len(loads) != 1:
                sys.exit(f"{case}: {len(loads)} loads for one slot, expected one at the branch")
            result, line = loads[0]
            lines = body.splitlines()
            start, end = block_bounds(lines)[block_of_line(lines, line)]
            terminator = ""
            for entry in reversed(lines[start:end]):
                if entry.strip():
                    terminator = entry.strip()
                    break
            targets = set(BRANCH_TARGET.findall(terminator))
            if not terminator.startswith("br i1") or not targets:
                sys.exit(
                    f"{case}: {result} stands in front of `{terminator[:60]}`, not of a conditional "
                    "branch: the anchor moved off the branch"
                )
            consumer_blocks = {
                block_of_line(lines, consumer)
                for consumer in range(len(lines))
                if re.search(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])", lines[consumer])
                and consumer != line
            }
            if len(consumer_blocks) < 2:
                sys.exit(
                    f"{case}: {result} is read in {sorted(consumer_blocks)}, so the branch no longer "
                    "serves readers on both sides of it"
                )
            if not (consumer_blocks & targets):
                sys.exit(
                    f"{case}: {result} is read only in {sorted(consumer_blocks)}, none of them a "
                    f"target of the branch ({sorted(targets)}): the load is not in front of the branch"
                )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
