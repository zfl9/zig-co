#!/usr/bin/env python3
"""Check that a value container's same-body readers share one slot load, in both gears.

A value container's result is written at every `br` that delivers into it, so its readers cannot use
the single-write preheader grouping that serves parameters, spilled values and call results. The
placement used to read the container's slot once per reader, which is the shortest live range and
the most loads. The narrow rule now groups the readers of one ordinary body: when every delivery
stands before the earliest reader, one load at that reader runs after a delivery on every path that
reaches the body and serves every reader.

The gear decides only where the slot lives: a container whose deliveries and reads share one segment
keeps it in an entry-zone alloca, a container whose value crosses a suspension keeps it in a frame
field. The grouping proof is the same, and so is this gate's question -- one load, serving both
readers.

The only observable is the pre-optimization IR. `zfn-value-container-two-reads` has one stack
container written by two `br`s before the join and read twice after it; the gate requires the
container alloca to carry one load, that load's result to have both readers, and the placement event
to keep the `stack` count. `zfn-value-container-frame-two-reads` delivers the same way, but both
readers run after a `@yield`, so the container's slot is a frame field; the gate requires the frame
field with two deliveries to carry one load with two readers and the event to keep `frame=1`.
`cancel-cleanup-value-container-two-reads` reads the container twice in a cancel cleanup: a cleanup
body has no suspension and its deliveries stand outside it, so the cancel guard's target block must
carry one load for both cleanup readers, while the ordinary return path keeps its own load. The
negative pin `cancel-cleanup-value-container-inner-delivery` defines the container inside the
cleanup; its deliveries stand after the cleanup entry, so the cancel target must carry no container
load and the two arm readers keep one load each. A fall back to per-reader placement would leave two
loads and pass every runtime assertion, which is why the IR is read at all.

Usage:
    python3 work/tools/gates/check-value-container-load.py [run-dir]

The optional run directory is a previous `run_pins` output; without it the gate compiles the pins.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    ALLOCA,
    LOAD,
    STORE,
    cancel_guard_targets,
    field_access,
    function_body,
    load_use_count,
    reachable_blocks,
)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-value-container-load"
# case, gear, expected (total, stack, frame) of the `value-container-placement` line, the number of
# event lines, the (readers, loads) totals across those lines, and the shape whose IR position the
# case also pins. The gear selects where the gate looks for the slot: an entry-zone alloca or a
# frame field.
CASES = (
    ("zfn-value-container-two-reads", "stack", (1, 1, 0), 1, 2, 1, "shared"),
    ("zfn-value-container-frame-two-reads", "frame", (1, 0, 1), 1, 2, 1, "shared"),
    ("cancel-cleanup-value-container-two-reads", "frame", (1, 0, 1), 1, 4, 3, "cleanup_entry"),
    ("cancel-cleanup-value-container-inner-delivery", "stack", (2, 2, 0), 2, 4, 4, "cleanup_refused"),
)
LABEL = re.compile(r"^[A-Za-z_][-A-Za-z0-9_.$]*:")
PLACEMENT = re.compile(
    r"value-container-placement: total=(\d+) stack=(\d+) frame=(\d+) "
    r"stack_bytes=(\d+) frame_bytes=(\d+)"
)
EVENT = re.compile(
    r"value-container-load: def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) "
    r"readers=(\d+) loads=(\d+)"
)


def slot_access(body: str, gear: str) -> dict[str, tuple[int, list[tuple[str, int]]]]:
    """Per slot of `gear`: its store count, and the (result, line index) of every load through it.

    Both gears answer the same question about the same shape; only the derivation of the storage
    differs. A stack container's slot is the alloca the planner issued, so the slot is the alloca's
    own value. A framed container's slot is a field of the frame, whose pointer is rebuilt per use,
    so a slot is a field index and the accesses are counted through every `getelementptr` of it
    (`field_access`).
    """
    if gear == "stack":
        allocas: set[str] = set()
        for line in body.splitlines():
            alloc = ALLOCA.match(line)
            if alloc is not None:
                allocas.add(alloc.group(1))
        slots: dict[str, tuple[int, list[tuple[str, int]]]] = {}
        for index, line in enumerate(body.splitlines()):
            store = STORE.match(line)
            if store is not None and store.group(1) in allocas:
                name = f"alloca {store.group(1)}"
                count, loads = slots.get(name, (0, []))
                slots[name] = (count + 1, loads)
                continue
            load = LOAD.match(line)
            if load is not None and load.group(2) in allocas:
                name = f"alloca {load.group(2)}"
                count, loads = slots.get(name, (0, []))
                slots[name] = (count, loads + [(load.group(1), index)])
        return slots
    return {
        f"frame field {field}": (len(stores), loads)
        for field, (stores, loads) in field_access(body).items()
    }


def block_of_line(lines: list[str], index: int) -> str:
    """The name of the basic block that holds `index`."""
    start = index
    while start >= 0 and LABEL.match(lines[start]) is None:
        start -= 1
    if start < 0:
        sys.exit(f"line {index} is not inside a block: the IR layout changed")
    return lines[start].split(":", 1)[0].strip()


def check_case(
    run: Pins,
    case: str,
    gear: str,
    placement: tuple[int, int, int],
    event_count: int,
    readers: int,
    laid: int,
    shape: str,
) -> None:
    ir_path = run.run_dir / f"t_{case}.pre.ll"
    if not ir_path.is_file():
        sys.exit(f"missing pre-optimization module {ir_path}")
    log_path = run.run_dir / f"t_{case}.c.log"
    if not log_path.is_file():
        sys.exit(f"missing compile log {log_path}")
    try:
        body = function_body(ir_path.read_text(errors="replace"), f"{case}.worker")
    except ValueError as error:
        sys.exit(f"{ir_path.name}: {error}")
    if body is None:
        sys.exit(f"missing worker symbol {case}.worker: the module or the case name changed")

    lines = body.splitlines()
    slots = slot_access(body, gear)
    candidates = [name for name, (stores, _) in slots.items() if stores >= 2]
    if shape not in ("shared", "cleanup_entry", "cleanup_refused"):
        sys.exit(f"{case}: unknown shape {shape!r}")
    if not candidates:
        sys.exit(f"{case}: no {gear} slot with two deliveries: the pin no longer reaches the shape")

    if shape == "shared":
        if len(candidates) != 1:
            sys.exit(f"{case}: expected one multi-delivery {gear} slot, found {sorted(candidates)}")
        name = candidates[0]
        container_loads = slots[name][1]
        if len(container_loads) != 1:
            sys.exit(
                f"{case}: the container {name} carries {len(container_loads)} loads; "
                "the same-body readers must share one"
            )
        result, load_index = container_loads[0]
        uses = load_use_count(body, lines[load_index])
        if uses != 2:
            sys.exit(f"{case}: the shared load {result} serves {uses} readers; the pin has two")
    else:
        targets = cancel_guard_targets(body)
        if not targets:
            sys.exit(f"{case}: no cancel guard target in the IR")
        inside: set[str] = set()
        for target in targets:
            inside |= reachable_blocks(lines, target)

        if shape == "cleanup_entry":
            if len(candidates) != 1:
                sys.exit(f"{case}: expected one multi-delivery {gear} slot, found {sorted(candidates)}")
            name = candidates[0]
            container_loads = slots[name][1]
            if len(container_loads) < 2:
                sys.exit(
                    f"{case}: the container {name} carries {len(container_loads)} loads; "
                    "the cleanup entry and the ordinary return path need separate loads"
                )
            cleanup_loads = [
                (result, index) for result, index in container_loads if block_of_line(lines, index) in inside
            ]
            if len(cleanup_loads) != 1:
                sys.exit(
                    f"{case}: the cleanup subtree carries {len(cleanup_loads)} container loads, "
                    "expected one at its entry"
                )
            result, load_index = cleanup_loads[0]
            block = block_of_line(lines, load_index)
            if block not in targets:
                sys.exit(f"{case}: {result} stands in {block}, not at the cleanup entry {sorted(targets)}")
            uses = load_use_count(body, lines[load_index])
            if uses != 2:
                sys.exit(f"{case}: the cleanup load {result} serves {uses} readers; the pin has two")
        else:
            inside_candidates: list[tuple[str, list[tuple[str, int]]]] = []
            for name, (stores, loads) in slots.items():
                if stores < 2:
                    continue
                inside_loads = [
                    (result, index) for result, index in loads if block_of_line(lines, index) in inside
                ]
                if inside_loads:
                    inside_candidates.append((name, inside_loads))
            if len(inside_candidates) != 1:
                sys.exit(
                    f"{case}: expected one multi-delivery slot in the cleanup subtree, "
                    f"found {sorted(name for name, _ in inside_candidates)}"
                )
            name, inside_loads = inside_candidates[0]
            if len(inside_loads) != 2:
                sys.exit(
                    f"{case}: the inner container {name} carries {len(inside_loads)} loads; "
                    "the two arm readers must keep one each"
                )
            for result, load_index in inside_loads:
                block = block_of_line(lines, load_index)
                if block in targets:
                    sys.exit(
                        f"{case}: {result} stands at the cleanup entry {block}, but its delivery "
                        "is inside the cleanup body"
                    )
                uses = load_use_count(body, lines[load_index])
                if uses != 1:
                    sys.exit(f"{case}: the arm load {result} serves {uses} readers; the pin has one")

    log_text = log_path.read_text(errors="replace")
    found = PLACEMENT.search(log_text)
    if found is None:
        sys.exit(f"{case}: missing value-container-placement line: the placement count is the other half of the pin")
    got = tuple(int(found.group(index)) for index in (1, 2, 3))
    if got != placement:
        sys.exit(f"{case}: value-container placement changed: total={got[0]} stack={got[1]} frame={got[2]}")
    events = EVENT.findall(log_text)
    if len(events) != event_count:
        sys.exit(f"{case}: expected {event_count} value-container-load event(s), found {len(events)}")
    readers_sum = sum(int(event[3]) for event in events)
    loads_sum = sum(int(event[4]) for event in events)
    if (readers_sum, loads_sum) != (readers, laid):
        sys.exit(
            f"{case}: value-container-load reported readers={readers_sum} loads={loads_sum}, "
            f"expected {readers}/{laid}"
        )
    if shape == "cleanup_refused" and any(event[2] == "cleanup_entry" for event in events):
        sys.exit(f"{case}: a cleanup_entry load was reported for a container delivered inside cleanup")


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins(tuple(case for case, *_ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    for case, gear, placement, event_count, readers, laid, shape in CASES:
        check_case(run, case, gear, placement, event_count, readers, laid, shape)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
