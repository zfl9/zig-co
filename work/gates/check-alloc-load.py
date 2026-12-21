#!/usr/bin/env python3
"""Check that a single-store local's same-segment loads share one load.

A local's user loads are not a single-write slot: the pass's load grouping engine cannot place
them, and a later load used to stand at every read. The narrow forwarding rule accepts one direct
store, at least two direct loads, and one segment that reaches the surviving load; every store in
the interval must have a destination other than the local, and a call or an unmodeled memory write
keeps the per-load shape. The store may stand in an ancestor body the body tree proves dominates
the first load, which is what covers a single-entry child block. The surviving load is the first
load after the store, and every later load is redirected to it.

A loop body is not single-entry, so the store cannot dominate a load inside it that way. That shape
moves the surviving load to the loop's preheader instead: one load per loop entry rather than one
per read per iteration. The move needs the store to dominate the container, every drive root that
reaches it to stand at or before it, and one segment to hold the container and every load. A store
inside the loop body fails the position proof and keeps the load in the body; a call between the
loads fails the interval proof and keeps both loads.

The observable is the pre-optimization IR. `alloc-two-reads-same-segment` has one store and two
loads in one segment; it must carry one load whose result serves both readers. The store-between
pin writes the local a second time, and the call-between pin puts an ordinary call between the
loads; both must keep two loads. `alloc-two-reads-child-block` puts the reads in a single-entry
child body, `alloc-two-reads-store-before-loop` puts them in a loop with the store before it, and
`alloc-two-reads-store-in-loop` puts the store inside the loop body. `zcall-alloc-load-arg` passes
the second load as a zcall argument, so the call-site setup must be filled from the surviving load.
The runtime assertions pass on either load count, which is why the IR is read at all.

A body the emitter lays down twice owes the answer twice: `cancel-cleanup-alloc-two-reads` declares
a local inside a `defer`, which the normal return path and the cancel clone each lower, so the
module carries two copies of it. The row names how many copies it expects, and every copy has to
carry the same load count and the same event; a rule that fires in one copy and refuses in the
other is exactly the asymmetry this check exists to catch.


Usage:
    python3 work/gates/check-alloc-load.py [run-dir]

The optional run directory is a previous `run_pins` output; without it the gate compiles the pins.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import ALLOCA, BLOCK, LOAD, STORE, function_body, load_use_count  # noqa: E402 (sibling helper)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-alloc-load"
# (case, surviving loads, stores, the shape the IR position must show, the placement line's
# counts, how many copies of the local the module carries)
CASES = (
    ("alloc-two-reads-same-segment", 1, 1, "shared", (1, 1, 0), 1),
    ("alloc-two-reads-store-between", 2, 2, "store", (1, 1, 0), 1),
    ("alloc-two-reads-call-between", 2, 1, "call", (1, 1, 0), 1),
    ("alloc-two-reads-child-block", 1, 1, "shared", (2, 2, 0), 1),
    ("alloc-two-reads-store-before-loop", 1, 1, "preheader", (3, 3, 0), 1),
    ("alloc-two-reads-store-in-loop", 1, 1, "body", (3, 3, 0), 1),
    ("alloc-two-reads-loop-call", 2, 1, "call", (3, 3, 0), 1),
    # The second read is a zcall argument: forwarding rewrites the live inner call argument, and the
    # site's setup reads it from that live call before the child frame is filled.
    ("zcall-alloc-load-arg", 1, 1, "shared", (1, 1, 0), 1),
    # The defer body is lowered twice (the normal path and the cancel clone), so the local
    # under test exists twice; both copies take the same rule and each lays one load.
    ("cancel-cleanup-alloc-two-reads", 1, 1, "shared", (3, 2, 1), 2),
)
PLACEMENT = re.compile(r"alloc-placement: func=\d+ total=(\d+) stack=(\d+) frame=(\d+)")
EVENT = re.compile(
    r"alloc-load: func=(\d+) def=(\d+) anchor=(\d+) readers=(\d+) loads=(\d+)"
)


def scan_accesses(body: str) -> tuple[dict[str, int], dict[str, list[tuple[str, int]]], dict[str, list[int]]]:
    """Allocas, their loads (value text, line index), and their store line indexes."""
    lines = body.splitlines()
    allocas: dict[str, int] = {}
    loads: dict[str, list[tuple[str, int]]] = {}
    stores: dict[str, list[int]] = {}
    for index, line in enumerate(lines):
        alloc = ALLOCA.match(line)
        if alloc is not None:
            allocas[alloc.group(1)] = index
            continue
        store = STORE.match(line)
        if store is not None and store.group(1) in allocas:
            stores.setdefault(store.group(1), []).append(index)
            continue
        load = LOAD.match(line)
        if load is not None and load.group(2) in allocas:
            loads.setdefault(load.group(2), []).append((load.group(1), index))
    return allocas, loads, stores


def block_of_line(lines: list[str], index: int) -> str:
    """The name of the block that holds the line at `index`."""
    block = "?"
    for at, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
        if at == index:
            return block
    return block


def block_bounds(lines: list[str], name: str) -> tuple[int, int] | None:
    start = None
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None and label.group(1) == name:
            start = index
            break
    if start is None:
        return None
    end = len(lines)
    for index in range(start + 1, len(lines)):
        if BLOCK.match(lines[index]) is not None:
            end = index
            break
    return start, end


BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def block_branch_targets(body: str, block: str) -> set[str]:
    lines = body.splitlines()
    bounds = block_bounds(lines, block)
    if bounds is None:
        return set()
    start, end = bounds
    targets: set[str] = set()
    for line in lines[start:end]:
        if re.search(r"\bbr\b", line) is None:
            continue
        targets.update(BRANCH_TARGET.findall(line))
    return targets


def back_edge_targets(body: str) -> set[str]:
    """Labels a branch reaches that stand earlier in the function than the branch itself."""
    lines = body.splitlines()
    starts: dict[str, int] = {}
    block = "?"
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            starts[block] = index
    targets: set[str] = set()
    block = "?"
    for line in lines:
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        if re.search(r"\bbr\b", line) is None:
            continue
        for target in BRANCH_TARGET.findall(line):
            if target in starts and starts[target] < starts[block]:
                targets.add(target)
    return targets


def is_preheader(body: str, block: str) -> bool:
    return bool(block_branch_targets(body, block) & back_edge_targets(body))


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins(tuple(case for case, _, _, _, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    for case, want_loads, want_stores, shape, placement_counts, copies in CASES:
        ir_path = run.run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing pre-optimization module {ir_path}")
        try:
            body = function_body(ir_path.read_text(errors="replace"), f"{case}.worker")
        except ValueError as error:
            sys.exit(f"{ir_path.name}: {error}")
        if body is None:
            sys.exit(f"missing worker symbol {case}.worker: the module or the case name changed")
        allocas, loads_by, stores_by = scan_accesses(body)
        # The store count isolates the local under test: it has one store (or two, for the
        # overwritten pin), and its loads are what the forwarding changed. The loop counters and
        # accumulators beside it carry more stores, so they cannot be mistaken for it. `copies`
        # counts the identical copies a body lowered twice produces.
        candidates = [name for name in allocas if len(stores_by.get(name, [])) == want_stores]
        if len(candidates) != copies:
            sys.exit(
                f"{case}: expected {copies} local alloca(s) with {want_stores} stores, "
                f"found {sorted(candidates)}"
            )
        # Every copy owes the same answer: a body lowered twice must not take the rule in one copy
        # and refuse it in the other.
        lines = body.splitlines()
        for name in sorted(candidates):
            loads = loads_by.get(name, [])
            stores = stores_by[name]
            if len(loads) != want_loads:
                sys.exit(
                    f"{case}: the alloc {name} carries {len(loads)} loads; "
                    f"the {shape} shape must carry {want_loads}"
                )
            if want_loads == 1:
                uses = load_use_count(body, lines[loads[0][1]])
                if uses != 2:
                    sys.exit(
                        f"{case}: the surviving load {loads[0][0]} of {name} serves {uses} readers; "
                        f"the pin has two"
                    )
                block = block_of_line(lines, loads[0][1])
                if shape == "preheader" and not is_preheader(body, block):
                    sys.exit(f"{case}: the load stands in block {block}, which is not a loop preheader")
                if shape == "body" and is_preheader(body, block):
                    sys.exit(f"{case}: the load stands in block {block}, a loop preheader; the store is in the loop")
            elif shape == "store":
                first, second = loads[0][1], loads[1][1]
                if not any(first < index < second for index in stores):
                    sys.exit(f"{case}: no store stands between the two loads of {name}")
            elif shape == "call":
                first, second = loads[0][1], loads[1][1]
                if not any(first < index < second and "call " in line and "tick" in line for index, line in enumerate(lines)):
                    sys.exit(f"{case}: no call stands between the two loads of {name}")
        log_path = run.run_dir / f"t_{case}.c.log"
        if not log_path.is_file():
            sys.exit(f"missing compile log {log_path}")
        log_text = log_path.read_text(errors="replace")
        events = EVENT.findall(log_text)
        if want_loads == 1:
            if len(events) != copies:
                sys.exit(f"{case}: expected {copies} alloc-load event(s), found {len(events)}")
            for event in events:
                readers, laid = (int(event[index]) for index in (3, 4))
                if (readers, laid) != (2, 1):
                    sys.exit(f"{case}: alloc-load reported readers={readers} loads={laid}, expected 2/1")
        elif events:
            sys.exit(f"{case}: alloc-load reported a forwarding that the IR kept: {events[0]}")
        placement = PLACEMENT.search(log_text)
        if placement is None:
            sys.exit(f"{case}: missing alloc-placement line: the stack count is the other half of the pin")
        total, stack, frame = (int(placement.group(index)) for index in (1, 2, 3))
        if (total, stack, frame) != placement_counts:
            sys.exit(
                f"{case}: alloc placement changed: total={total} stack={stack} frame={frame}; "
                f"the pin has {placement_counts}"
            )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
