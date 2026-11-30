#!/usr/bin/env python3
"""Check where the lowering places a frame slot's load.

A value a suspension separates from one of its reads parks itself in a frame slot (a register value
at its definition, a framed resume value at its yield's continuation) and is read back through that
slot. The load used to sit at every reader, so one definition cost one load per reader. The
placement rule now groups readers by where they run:

  * readers ordered by body-tree dominance share the earliest reader that reaches them: a body's
    members execute in emission order, a single-entry `block`/`inline` body's reader carries into its
    parent when no branch to the block precedes it, and an ancestor-body reader stands before every
    child body on the reader's path. The anchor runs before every member it serves and the count per
    iteration is unchanged;
  * a group whose readers all repeat inside one drive and share an enclosing cycle container moves
    the load to the container's preheader, which runs once per entry instead of once per iteration;
  * anything the two steps cannot prove keeps one load per reader.

An anchor is only admissible when no suspend point stands between it and every reader it serves: a
drive that resumes at a continuation skips the load, and a reader on that path would then name a load
that never ran. The anchor also has to stay behind the definition's store, so a container that holds
the definition cannot carry the load; the log's `anchor` and `def` are instruction indices, and the
position guard is exactly `anchor` behind `def`.

This gate reads the pre-optimization IR of ten corpus cases plus the frame-slot load count lines of
their compile logs. The two source kinds report under their own event names -- `register-value-load`
for a register value, `resume-value-load` for a framed resume value -- and this gate owns the frame
slot half of both, so it accepts either event:

  * two readers of one value in one segment: one same-body load for both;
  * two readers with a `@yield`, and two with a `zcall`, between them: two loads must stay, because
    the resumed drive enters between them;
  * two readers in the two arms of an `if`: two loads must stay, because neither rule covers readers
    of different bodies with no shared container;
  * two readers in a loop body: one preheader load for the drive, not one load per iteration;
  * a value defined inside the loop body and read there: the load must stay behind its own store,
    i.e. at a reader inside the loop, not at the loop's preheader, where the second iteration would
    read the first one's bytes;
  * three cases for a framed resume value: the same-body group, the two-readers-across-a-yield
    shape, and the loop preheader. An unshared resume-value load names `continuation` rather than
    `def_reader`: the slot's only write is the yield's continuation;
  * a value read in a loop-switch case whose other case holds a `zcall`: the call's continuation
    reaches the switch head through the dispatch, so the root proof keeps the load at the reader even
    though the anchor query passes. The case pins the root proof's independent work.

The IR count is the number of loads through the frame field the definition owns. The field is found
structurally -- the frame's field that is stored once and loaded at least once, which is the shape a
value with a slot gives its slot; the program counter is excluded by identity, because a body with
one suspension stores it once too -- and the multiset of those fields' load counts must equal the
`register-value-load` / `resume-value-load` lines' `loads`. Every one of those loads must be read by something: standing in the
right block is not a placement, and a load nobody reads is what a reader re-pointed by another
rewrite leaves behind.

The shape the container rule rejects on its own -- a definition inside a container body with a reader
outside it -- is not constructible for a register value: AIR operands can only name instructions laid
down before them, a body's instructions are contiguous, and a value's scope does not leave its body.
That guard therefore has no corpus case of its own; the loop-body-definition case pins the same side
of it (the definition inside the loop keeps its load inside the loop).

Usage:
    python3 work/tools/gates/check-spill-load.py [run-dir]

With no argument the pins are run through the corpus engine; `run-dir` reads an existing run (the
teeth sweep doctors one to show the gate goes red).
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-spill-load"
# case, expected (uses, loads) per frame-slot load line, the anchor kinds those lines may name, and
# the expected placement of the frame load. A case with more than one definition (a spilled register
# value beside a framed resume value) names the kinds it must stay within; the per-line pin is the
# (uses, loads) pair, which is what grouping changes.
CASES = (
    ("zfn-spill-load-body-first", ((2, 1),), {"body_first"}, "reader"),
    ("zfn-spill-load-yield-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-spill-load-zcall-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-spill-load-if-arms", ((2, 2),), {"def_reader"}, "reader"),
    ("zfn-spill-load-loop-body", ((2, 1),), {"container"}, "preheader"),
    ("zfn-spill-load-container-def", ((1, 1),), {"def_reader"}, "reader"),
    ("zfn-spill-load-resume-body-first", ((2, 1),), {"body_first"}, "reader"),
    ("zfn-spill-load-resume-yield-between", ((2, 2), (1, 1)), {"continuation", "def_reader"}, "reader"),
    ("zfn-spill-load-resume-loop-body", ((2, 1),), {"container"}, "preheader"),
    ("zfn-spill-load-root-in-loop", ((1, 1),), {"def_reader"}, "reader"),
)
ANCHOR_KINDS = {"def_reader", "continuation", "body_first", "container"}
EVENT = re.compile(
    r"(?:register-value-load|resume-value-load): def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) uses=(\d+) loads=(\d+)"
)
VALUE = r"%[-A-Za-z$._0-9]+"
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
GEP = re.compile(r"^\s*(" + VALUE + r") = getelementptr inbounds .*?, ptr (" + VALUE + r"), i32 0, i32 (\d+)(?:,.*)?$")
LOAD = re.compile(r"^\s*(" + VALUE + r") = load (i8|" + VALUE + r"|[^,\n]*), ptr (" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")")
SWITCH_ON = re.compile(r"^\s*switch i8 " + VALUE + r",")
BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def frame_fields(body: str) -> tuple[int, dict[str, int]]:
    """The frame's program-counter field index and its slot-pointer values by GEP result.

    The frame is the struct parameter whose field zero is loaded as the program counter and switched
    on: that pair is the entry dispatch, and it is the one access every zfn body starts with. Anchoring
    the derivation on the dispatch keeps the search from picking the task head, whose fields are
    also constant-index GEPs of a parameter. The dispatch field itself is returned separately: it is
    stored once (the yield parks the task) and loaded once (the dispatch), which is the same shape a
    spilled value's slot has, so the caller has to exclude it by identity rather than by shape.
    """
    gepts: dict[str, tuple[str, int]] = {}
    for line in body.splitlines():
        fact = GEP.match(line)
        if fact is not None:
            gepts[fact.group(1)] = (fact.group(2), int(fact.group(3)))
    loads: dict[str, tuple[str, str]] = {}
    for line in body.splitlines():
        fact = LOAD.match(line)
        if fact is not None:
            loads[fact.group(1)] = (fact.group(2), fact.group(3))
    frame = None
    for line in body.splitlines():
        if SWITCH_ON.match(line) is None:
            continue
        switched = re.search(r"switch i8 (" + VALUE + r"),", line)
        if switched is None or switched.group(1) not in loads:
            continue
        element_ty, pointer = loads[switched.group(1)]
        if element_ty != "i8" or pointer not in gepts:
            continue
        base, index = gepts[pointer]
        if index != 0:
            continue
        frame = base
        break
    if frame is None:
        sys.exit("no entry dispatch found: the frame's program-counter field could not be located")
    return 0, {result: index for result, (base, index) in gepts.items() if base == frame}


def field_access(body: str) -> dict[int, tuple[list[int], list[tuple[str, int]]]]:
    """Per frame field: the store line indexes, and the (result, line index) of every load.

    The program-counter field is dropped: it is written by every yield and every call and read by the
    entry dispatch, so it shares the spilled value's one-store-one-load shape in a body with exactly
    one suspension.
    """
    pc_field, fields = frame_fields(body)
    stores: dict[int, list[int]] = {}
    loads: dict[int, list[tuple[str, int]]] = {}
    for index, line in enumerate(body.splitlines()):
        store = STORE.match(line)
        if store is not None and store.group(1) in fields:
            stores.setdefault(fields[store.group(1)], []).append(index)
        load = LOAD.match(line)
        if load is not None and load.group(3) in fields:
            loads.setdefault(fields[load.group(3)], []).append((load.group(1), index))
    return {
        field: (stores.get(field, []), loads.get(field, []))
        for field in set(stores) | set(loads)
        if field != pc_field
    }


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
        sys.exit("usage: check-spill-load.py [run-dir]")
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
                f"{case}: {len(events)} frame-slot load line(s), expected {len(expected)}: "
                "a definition stopped taking a slot, or a helper zfn started spilling"
            )
        got = sorted((int(event.group(4)), int(event.group(5))) for event in events)
        if got != sorted(expected):
            sys.exit(f"{case}: frame-slot load (uses, loads) lines {got}, expected {sorted(expected)}")
        for event in events:
            kind = event.group(3)
            if kind not in ANCHOR_KINDS:
                sys.exit(f"{case}: {event.group(0)}: `{kind}` is not in the anchor-kind closed set")
            if kind not in anchor_kinds:
                sys.exit(f"{case}: anchor_kind={kind}, expected one of {sorted(anchor_kinds)}: {event.group(0)}")
            uses, loads = int(event.group(4)), int(event.group(5))
            if loads < 1 or loads > uses:
                sys.exit(f"{case}: {event.group(0)}: loads must be between 1 and uses")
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
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
