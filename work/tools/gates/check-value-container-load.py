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
field with two deliveries to carry one load with two readers and the event to keep `frame=1`. A fall
back to per-reader placement would leave two loads and pass every runtime assertion in both cases,
which is why the IR is read at all.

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
    field_access,
    function_body,
    load_use_count,
)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-value-container-load"
# case, gear, expected (total, stack, frame) of the `value-container-placement` line. The gear also
# selects where the gate looks for the slot: an entry-zone alloca or a frame field.
CASES = (
    ("zfn-value-container-two-reads", "stack", (1, 1, 0)),
    ("zfn-value-container-frame-two-reads", "frame", (1, 0, 1)),
)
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


def check_case(run: Pins, case: str, gear: str, placement: tuple[int, int, int]) -> None:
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

    slots = slot_access(body, gear)
    candidates = [name for name, (stores, _) in slots.items() if stores >= 2]
    if not candidates:
        sys.exit(f"{case}: no {gear} slot with two deliveries: the pin no longer reaches the shape")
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
    uses = load_use_count(body, body.splitlines()[load_index])
    if uses != 2:
        sys.exit(f"{case}: the shared load {result} serves {uses} readers; the pin has two")

    log_text = log_path.read_text(errors="replace")
    found = PLACEMENT.search(log_text)
    if found is None:
        sys.exit(f"{case}: missing value-container-placement line: the placement count is the other half of the pin")
    got = tuple(int(found.group(index)) for index in (1, 2, 3))
    if got != placement:
        sys.exit(f"{case}: value-container placement changed: total={got[0]} stack={got[1]} frame={got[2]}")
    events = EVENT.findall(log_text)
    if len(events) != 1:
        sys.exit(f"{case}: expected one value-container-load event, found {len(events)}")
    readers, laid = (int(events[0][index]) for index in (3, 4))
    if (readers, laid) != (2, 1):
        sys.exit(f"{case}: value-container-load reported readers={readers} loads={laid}, expected 2/1")


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins(tuple(case for case, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    for case, gear, placement in CASES:
        check_case(run, case, gear, placement)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
