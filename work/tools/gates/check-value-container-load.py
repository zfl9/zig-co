#!/usr/bin/env python3
"""Check a value container's slot loads: the shared anchors and the refusals.

A value container's result is written at every `br` that delivers into it, so the single-write
preheader grouping that serves parameters, spilled values and call results does not apply. The
placement used to read the container's slot once per reader, which is the shortest live range and
the most loads. Four rules are pinned here:

- the same-body rule: when every delivery stands before the earliest reader of one ordinary body,
  one load at that reader runs after a delivery on every path that reaches the body and serves every
  reader;
- the delivery-coverage rule: a typed container delivers on every path that leaves its body, so a
  cycle container's preheader (`zfn-value-container-loop`) or a conditional branch
  (`zfn-value-container-branch`, `...-branch-frame`) may carry the load when the container dominates
  the anchor and every delivery stands behind the container and before the anchor;
- the refusals: a container defined inside the loop body keeps the body-local anchor
  (`zfn-value-container-loop-inner`), and two mutually exclusive arms with nothing read behind the
  join keep one load each (`zfn-value-container-sibling-arms`);
- the cleanup rules: a cleanup body reads one entry load when its deliveries stand outside it, and
  keeps its body grouping when a delivery stands inside.

The gear decides only where the slot lives: a container whose deliveries and reads share one segment
keeps it in an entry-zone alloca, a container whose value crosses a suspension keeps it in a frame
field. The grouping proofs are the same, and so is this gate's question.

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

The stack pins hold their container in a `u64` slot and keep every other local narrower, so the
container alloca is the one `i64` alloca and the gate can name it. Each load's
use count is the reader count divided by the load count: one load serving three readers is 3, two
sibling loads serving one each are 1. The event's `anchor_kind` names the decision the IR alone
cannot prove from a count (a preheader load and a body load are one load either way).

Usage:
    python3 work/tools/gates/check-value-container-load.py [run-dir]

The optional run directory is a previous `run_pins` output; without it the gate compiles the pins.
"""

import dataclasses
import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    ALLOCA,
    STORE,
    TYPED_LOAD,
    cancel_guard_targets,
    field_access,
    function_body,
    load_use_count,
    reachable_blocks,
)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-value-container-load"


@dataclasses.dataclass(frozen=True)
class Case:
    """One pin and what the gate must find in it.

    `shape` selects the assertion family. `anchor` is the `anchor_kind` the event must report; it
    names a decision a load count cannot prove (a preheader load and a body load are one load
    either way). `pointee` restricts the stack-slot search to one alloca type, which is how the
    delivery-coverage pins name their container among the body's other locals.
    """

    name: str
    gear: str
    placement: tuple[int, int, int]
    event_count: int
    readers: int
    laid: int
    shape: str
    anchor: str | None = None
    pointee: str | None = None


# case, gear, expected (total, stack, frame) of the `value-container-placement` line, the number of
# event lines, the (readers, loads) totals across those lines, and the shape whose IR position the
# case also pins. The gear selects where the gate looks for the slot: an entry-zone alloca or a
# frame field.
CASES = (
    Case("zfn-value-container-two-reads", "stack", (1, 1, 0), 1, 2, 1, "shared"),
    Case("zfn-value-container-frame-two-reads", "frame", (1, 0, 1), 1, 2, 1, "shared"),
    Case(
        "cancel-cleanup-value-container-two-reads", "frame", (1, 0, 1), 1, 4, 3, "cleanup_entry"
    ),
    Case(
        "cancel-cleanup-value-container-inner-delivery", "stack", (2, 2, 0), 2, 4, 4, "cleanup_refused"
    ),
    Case("zfn-value-container-loop", "stack", (1, 1, 0), 1, 3, 1, "loads", "cycle_container", "i64"),
    Case("zfn-value-container-branch", "stack", (1, 1, 0), 1, 3, 1, "loads", "branch", "i64"),
    Case("zfn-value-container-branch-frame", "frame", (1, 0, 1), 1, 3, 1, "loads", "branch"),
    Case("zfn-value-container-loop-inner", "stack", (1, 1, 0), 1, 2, 1, "loads", "body_first", "i64"),
    Case(
        "zfn-value-container-sibling-arms", "stack", (1, 1, 0), 1, 2, 2, "loads", "def_reader", "i64"
    ),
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


STORE_TYPE = re.compile(r"^\s*store\s+([^,\n]+?)\s")


def slot_access(
    body: str, gear: str, pointee: str | None
) -> dict[str, tuple[int, list[tuple[str, int]]]]:
    """Per slot of `gear`: its store count, and the (result, line index) of every load through it.

    Both gears answer the same question about the same shape; only the derivation of the storage
    differs. A stack container's slot is the alloca the planner issued, so the slot is the alloca's
    own value. A framed container's slot is a field of the frame, whose pointer is rebuilt per use,
    so a slot is a field index and the accesses are counted through every `getelementptr` of it
    (`field_access`).

    `pointee` restricts the stack search to accesses of one type. The delivery-coverage pins hold
    their container in a `u64` alloca and keep every other local narrower, so the type names the
    container among the body's other locals; a frame field is named by its delivery count instead,
    because the field table does not carry the pointee.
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
                if pointee is not None:
                    store_type = STORE_TYPE.match(line)
                    if store_type is None or store_type.group(1).strip() != pointee:
                        continue
                name = f"alloca {store.group(1)}"
                count, loads = slots.get(name, (0, []))
                slots[name] = (count + 1, loads)
                continue
            load = TYPED_LOAD.match(line)
            if load is not None and load.group(3) in allocas:
                if pointee is not None and load.group(2).strip() != pointee:
                    continue
                name = f"alloca {load.group(3)}"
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


def check_case(run: Pins, case: Case) -> None:
    ir_path = run.run_dir / f"t_{case.name}.pre.ll"
    if not ir_path.is_file():
        sys.exit(f"missing pre-optimization module {ir_path}")
    log_path = run.run_dir / f"t_{case.name}.c.log"
    if not log_path.is_file():
        sys.exit(f"missing compile log {log_path}")
    try:
        body = function_body(ir_path.read_text(errors="replace"), f"{case.name}.worker")
    except ValueError as error:
        sys.exit(f"{ir_path.name}: {error}")
    if body is None:
        sys.exit(f"missing worker symbol {case.name}.worker: the module or the case name changed")

    lines = body.splitlines()
    slots = slot_access(body, case.gear, case.pointee)
    candidates = [name for name, (stores, _) in slots.items() if stores >= 2]
    if case.shape not in ("shared", "loads", "cleanup_entry", "cleanup_refused"):
        sys.exit(f"{case.name}: unknown shape {case.shape!r}")
    if not candidates:
        sys.exit(f"{case.name}: no {case.gear} slot with two deliveries: the pin no longer reaches the shape")

    if case.shape == "loads":
        if len(candidates) != 1:
            sys.exit(
                f"{case.name}: expected one multi-delivery {case.gear} slot, "
                f"found {sorted(candidates)}"
            )
        name = candidates[0]
        container_loads = slots[name][1]
        if len(container_loads) != case.laid:
            sys.exit(
                f"{case.name}: the container {name} carries {len(container_loads)} loads; "
                f"expected {case.laid}"
            )
        if case.readers % case.laid != 0:
            sys.exit(f"{case.name}: {case.readers} readers do not split over {case.laid} loads")
        want_uses = case.readers // case.laid
        for result, load_index in container_loads:
            uses = load_use_count(body, lines[load_index])
            if uses != want_uses:
                sys.exit(
                    f"{case.name}: the load {result} serves {uses} readers; expected {want_uses}"
                )
    elif case.shape == "shared":
        if len(candidates) != 1:
            sys.exit(
                f"{case.name}: expected one multi-delivery {case.gear} slot, "
                f"found {sorted(candidates)}"
            )
        name = candidates[0]
        container_loads = slots[name][1]
        if len(container_loads) != 1:
            sys.exit(
                f"{case.name}: the container {name} carries {len(container_loads)} loads; "
                "the same-body readers must share one"
            )
        result, load_index = container_loads[0]
        uses = load_use_count(body, lines[load_index])
        if uses != 2:
            sys.exit(f"{case.name}: the shared load {result} serves {uses} readers; the pin has two")
    else:
        targets = cancel_guard_targets(body)
        if not targets:
            sys.exit(f"{case.name}: no cancel guard target in the IR")
        inside: set[str] = set()
        for target in targets:
            inside |= reachable_blocks(lines, target)

        if case.shape == "cleanup_entry":
            if len(candidates) != 1:
                sys.exit(
                    f"{case.name}: expected one multi-delivery {case.gear} slot, "
                    f"found {sorted(candidates)}"
                )
            name = candidates[0]
            container_loads = slots[name][1]
            if len(container_loads) < 2:
                sys.exit(
                    f"{case.name}: the container {name} carries {len(container_loads)} loads; "
                    "the cleanup entry and the ordinary return path need separate loads"
                )
            cleanup_loads = [
                (result, index)
                for result, index in container_loads
                if block_of_line(lines, index) in inside
            ]
            if len(cleanup_loads) != 1:
                sys.exit(
                    f"{case.name}: the cleanup subtree carries {len(cleanup_loads)} container loads, "
                    "expected one at its entry"
                )
            result, load_index = cleanup_loads[0]
            block = block_of_line(lines, load_index)
            if block not in targets:
                sys.exit(
                    f"{case.name}: {result} stands in {block}, "
                    f"not at the cleanup entry {sorted(targets)}"
                )
            uses = load_use_count(body, lines[load_index])
            if uses != 2:
                sys.exit(
                    f"{case.name}: the cleanup load {result} serves {uses} readers; the pin has two"
                )
        else:
            inside_candidates: list[tuple[str, list[tuple[str, int]]]] = []
            for name, (stores, loads) in slots.items():
                if stores < 2:
                    continue
                inside_loads = [
                    (result, index)
                    for result, index in loads
                    if block_of_line(lines, index) in inside
                ]
                if inside_loads:
                    inside_candidates.append((name, inside_loads))
            if len(inside_candidates) != 1:
                sys.exit(
                    f"{case.name}: expected one multi-delivery slot in the cleanup subtree, "
                    f"found {sorted(name for name, _ in inside_candidates)}"
                )
            name, inside_loads = inside_candidates[0]
            if len(inside_loads) != 2:
                sys.exit(
                    f"{case.name}: the inner container {name} carries {len(inside_loads)} loads; "
                    "the two arm readers must keep one each"
                )
            for result, load_index in inside_loads:
                block = block_of_line(lines, load_index)
                if block in targets:
                    sys.exit(
                        f"{case.name}: {result} stands at the cleanup entry {block}, "
                        "but its delivery is inside the cleanup body"
                    )
                uses = load_use_count(body, lines[load_index])
                if uses != 1:
                    sys.exit(
                        f"{case.name}: the arm load {result} serves {uses} readers; the pin has one"
                    )

    log_text = log_path.read_text(errors="replace")
    found = PLACEMENT.search(log_text)
    if found is None:
        sys.exit(
            f"{case.name}: missing value-container-placement line: "
            "the placement count is the other half of the pin"
        )
    got = tuple(int(found.group(index)) for index in (1, 2, 3))
    if got != case.placement:
        sys.exit(
            f"{case.name}: value-container placement changed: "
            f"total={got[0]} stack={got[1]} frame={got[2]}"
        )
    events = EVENT.findall(log_text)
    if len(events) != case.event_count:
        sys.exit(
            f"{case.name}: expected {case.event_count} value-container-load event(s), "
            f"found {len(events)}"
        )
    readers_sum = sum(int(event[3]) for event in events)
    loads_sum = sum(int(event[4]) for event in events)
    if (readers_sum, loads_sum) != (case.readers, case.laid):
        sys.exit(
            f"{case.name}: value-container-load reported readers={readers_sum} loads={loads_sum}, "
            f"expected {case.readers}/{case.laid}"
        )
    if case.anchor is not None and events[0][2] != case.anchor:
        sys.exit(
            f"{case.name}: the event reports anchor_kind={events[0][2]}, "
            f"expected {case.anchor}"
        )
    if case.shape == "cleanup_refused" and any(event[2] == "cleanup_entry" for event in events):
        sys.exit(
            f"{case.name}: a cleanup_entry load was reported for a container delivered inside cleanup"
        )


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins(tuple(case.name for case in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    for case in CASES:
        check_case(run, case)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
