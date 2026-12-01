#!/usr/bin/env python3
"""Check where the lowering places a resume value's load.

A `@yield` resume value has two gears, and both read back through `resume-value-load`:

  * direct: the value stays in the driver-written `.resuming` payload. No frame slot, no save; each
    reader loads the payload.
  * frame: the value crosses a suspension, so the yield's continuation saves it into a frame slot and
    the readers load the slot.

The load used to sit at every reader, so one definition cost one load per reader. It is now grouped
like any other placement: one load at the earliest anchor that reaches its readers (the same body, a
dominating block, or an ancestor body), one per cycle container's preheader when the body repeats
inside one drive, and one per reader when no shared anchor orders them (the two arms of an `if` run
on separate paths, so each arm keeps its own load). For a framed value an unshared load names
`continuation` rather than `def_reader`: the slot's only write is the yield's continuation. For a
direct value the per-reader shape is not an error -- it is the shape the grouping refuses to share.

This gate reads the pre-optimization IR of seven corpus cases plus the `resume-value-load` lines of
their compile logs. The four direct cases:

  * two readers in one segment: one payload load for both, at the earlier reader;
  * two readers in the two arms of an `if`: one load per arm, each in the arm's block. A shared
    anchor would have to stand at or before the branch, which is the trade `closed-issues.md`
    records as not taken;
  * one reader inside an `if` arm: the reader is the anchor, so the load lives in the arm. An entry
    anchor would run it on the path that does not read the value;
  * one reader inside a loop body: the load is hoisted to the loop's preheader, one per loop entry
    instead of once per iteration.

The three framed cases repeat the shared shapes on a slot: the same-body group, the
two-readers-across-a-yield shape, and the loop preheader. The anchor must stay behind the
definition's store; the log's `anchor` and `def` are instruction indices, and the position guard is
exactly `anchor` behind `def`. In the across-a-yield case the first read shares the save's payload
load (it runs in the save's segment), while the second read is past the next suspension and keeps
the slot load; its line is `uses=2 loads=1`.

Direct gear: the payload pointer is found structurally -- a `getelementptr` into the task's
`.resuming` union, whose own base is a `getelementptr` into the task parameter. The count of loads
through it must equal the `loads` the count line reports, every one of those loads must be read by
another instruction (a load nobody reads is what a reader re-pointed by another rewrite leaves
behind), and each reader must be laid down after the load -- the load has to run first, which is the
whole claim of the shared anchor.

Frame gear: the frame slot is the frame's field that is stored once and loaded at least once, with
the program counter excluded by identity. The multiset of those fields' load counts must equal the
`loads` the lines report, every load must be read, and the first slot's block is checked against the
pinned placement (a reader position, or a loop preheader).

Blind spots, by construction:
  * the direct payload test keys on the union type name the task layout gives it, so a case whose
    task is spelled differently keeps no pointer and the gate reports the shape change;
  * the direct order check compares line indexes, which is emission order for one straight-line
    region: a load placed in an earlier block after the readers' block would pass, so the gate pins
    the count and the reachability the lowering has to prove, not dominance itself;
  * only the pins are read, so another corpus case may spend more loads without failing here.

Usage:
    python3 work/tools/gates/check-resume-value-load.py [run-dir]

With no argument the pins are run through the corpus engine; `run-dir` reads an existing run (the
teeth sweep doctors one to show the gate goes red).
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-resume-value-load"
# case, gear, expected (uses, loads) per resume-value-load line, the anchor kinds those lines may
# name, and the placement shape the IR also pins. `direct` shapes: `shared` (one load for several
# readers), `per_arm` (one load per arm block), `one_reader` (the load lives in the reader's arm),
# `loop` (the load is hoisted to the loop's preheader). `frame` shapes: `reader` or `preheader`.
CASES = (
    ("zfn-resume-value-load-direct-same-segment", "direct", ((2, 1),), {"body_first"}, "shared"),
    ("zfn-resume-value-load-direct-if-arms", "direct", ((2, 2),), {"def_reader"}, "per_arm"),
    ("zfn-resume-value-load-direct-one-reader", "direct", ((1, 1),), {"def_reader"}, "one_reader"),
    ("zfn-resume-value-load-direct-loop", "direct", ((1, 1),), {"container"}, "loop"),
    ("zfn-resume-value-load-frame-body-first", "frame", ((2, 1),), {"body_first"}, "reader"),
    ("zfn-resume-value-load-frame-yield-between", "frame", ((2, 1),), {"continuation"}, "reader"),
    ("zfn-resume-value-load-frame-loop-body", "frame", ((2, 1),), {"container"}, "preheader"),
)
ANCHOR_KINDS = {"def_reader", "continuation", "body_first", "container"}
EVENT = re.compile(
    r"resume-value-load: def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) uses=(\d+) loads=(\d+)"
)
VALUE = r"%[-A-Za-z$._0-9]+"
GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds (.*?), ptr (" + VALUE + r"), i32 0, i32 (\d+)$"
)
SLOT_GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds .*?, ptr (" + VALUE + r"), i32 0, i32 (\d+)(?:,.*)?$"
)
LOAD = re.compile(r"^\s*(" + VALUE + r") = load (i8|" + VALUE + r"|[^,\n]*), ptr (" + VALUE + r")")
LABEL = re.compile(r"^[A-Za-z0-9_.$]+:$|^[A-Za-z0-9_.$]+:.*$")
BRANCH = re.compile(r"^\s*(?:br i1 |switch )")
TASK_UNION = re.compile(r'^%"[^"]*__union_\d+"$')
TASK = re.compile(r'^%".*Task\(.*\)"$')
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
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


def payload_pointers(body: str) -> set[str]:
    """The values that point at the task's `.resuming` payload.

    The chain is fixed by the task layout: a `getelementptr` into the task struct reaches the
    `.resuming` union field, and the payload is that union's first member. Anything else that
    happens to be an aggregate is not a payload read, which is what keeps the count from picking up
    a stack copy of the value.
    """
    gepts: dict[str, tuple[str, str, int]] = {}
    for line in body.splitlines():
        fact = GEP.match(line)
        if fact is not None:
            gepts[fact.group(1)] = (fact.group(2), fact.group(3), int(fact.group(4)))
    found: set[str] = set()
    for result, (element, base, index) in gepts.items():
        if not TASK_UNION.match(element.strip()) or index != 0:
            continue
        owner = gepts.get(base)
        if owner is None or TASK.match(owner[0].strip()) is None:
            continue
        found.add(result)
    return found


def block_span(lines: list[str], index: int) -> tuple[int, int]:
    """The label line and the end of the basic block that holds `index`."""
    start = index
    while start >= 0 and LABEL.match(lines[start]) is None:
        start -= 1
    end = index + 1
    while end < len(lines) and LABEL.match(lines[end]) is None:
        end += 1
    return start, end


def load_result_is_read(body: str, result: str) -> bool:
    """Whether some other instruction in the body names the value this load defines."""
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return len(re.findall(pattern, body)) > 1


def preheader_head(lines: list[str], index: int) -> str | None:
    """The loop head a preheader load stands in front of, or None.

    The load is registered on the cycle container, so it is the last instruction of the preheader
    block and that block's terminator is the branch into the loop. The head counts only when some
    later block branches back to it: that is what makes the load's block a preheader rather than
    any block in front of a conditional.
    """
    start, end = block_span(lines, index)
    # LLVM separates blocks with a blank line, so the terminator is the last non-empty line.
    terminator = ""
    for line in reversed(lines[start:end]):
        if line.strip():
            terminator = line.strip()
            break
    match = re.match(r"br label %([-A-Za-z$._0-9]+)", terminator)
    if match is None:
        return None
    head = match.group(1)
    back_edge = re.compile(r"label %" + re.escape(head) + r"(?:,|\s*$)")
    if not any(back_edge.search(line) for line in lines[end:]):
        return None
    return head


def consumer_lines(body: str, result: str) -> list[int]:
    """The line indexes that name `result`, excluding the load that defines it."""
    pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
    return [index for index, line in enumerate(body.splitlines()) if pattern.search(line)]


def frame_fields(body: str) -> tuple[int, dict[str, int]]:
    """The frame's program-counter field index and its slot-pointer values by GEP result.

    The frame is the struct parameter whose field zero is loaded as the program counter and switched
    on: that pair is the entry dispatch, and it is the one access every zfn body starts with.
    Anchoring the derivation on the dispatch keeps the search from picking the task head, whose
    fields are also constant-index GEPs of a parameter. The dispatch field itself is returned
    separately: it is stored once (the yield parks the task) and loaded once (the dispatch), which is
    the same shape a spilled value's slot has, so the caller has to exclude it by identity rather
    than by shape.
    """
    gepts: dict[str, tuple[str, int]] = {}
    for line in body.splitlines():
        fact = SLOT_GEP.match(line)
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
        sys.exit("usage: check-resume-value-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
    else:
        pins = run_pins(tuple(case for case, *_ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run_dir = pins.run_dir
    for case, gear, expected, anchor_kinds, shape in CASES:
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
        if gear == "direct":
            if len(events) != 1:
                sys.exit(
                    f"{case}: {len(events)} resume-value-load line(s), expected 1: either the direct "
                    "placement stopped being counted, or the case gained a second resume value"
                )
        elif len(events) != len(expected):
            sys.exit(
                f"{case}: {len(events)} resume-value-load line(s), expected {len(expected)}: "
                "a definition stopped taking a slot, or a helper zfn started spilling"
            )
        for event in events:
            kind = event.group(3)
            if kind not in ANCHOR_KINDS:
                sys.exit(f"{case}: {event.group(0)}: `{kind}` is not in the anchor-kind closed set")
            if kind not in anchor_kinds:
                sys.exit(f"{case}: anchor_kind={kind}, expected one of {sorted(anchor_kinds)}: {event.group(0)}")
            if int(event.group(2)) <= int(event.group(1)):
                sys.exit(
                    f"{case}: {event.group(0)}: the anchor is not behind the yield, so the load can read "
                    "the payload the previous dispatch wrote"
                )

        if gear == "direct":
            got = (int(events[0].group(4)), int(events[0].group(5)))
            if got != expected[0]:
                sys.exit(f"{case}: {events[0].group(0)}: (uses, loads)={got}, expected {expected[0]}")
            pointers = payload_pointers(body)
            if len(pointers) != 1:
                sys.exit(
                    f"{case}: found {len(pointers)} payload pointer(s), expected 1: the payload read is "
                    "spelled differently than the task layout names it"
                )
            lines = body.splitlines()
            loads = [
                (fact.group(1), index)
                for index, line in enumerate(lines)
                if (fact := LOAD.match(line)) is not None and fact.group(3) in pointers
            ]
            if len(loads) != expected[0][1]:
                sys.exit(
                    f"{case}: the IR loads the payload {len(loads)} time(s), the log says "
                    f"{expected[0][1]}: the count line and the body disagree"
                )
            for result, index in loads:
                if not load_result_is_read(body, result):
                    sys.exit(
                        f"{case}: {result}: the load is read by nothing, so the reader it was hung for "
                        "was re-pointed by an earlier rewrite"
                    )
                consumers = [line for line in consumer_lines(body, result) if line != index]
                if any(line < index for line in consumers):
                    sys.exit(
                        f"{case}: {result}: a reader is laid down before the load, so the load does not "
                        "run on every path that reads it"
                    )
                start, end = block_span(lines, index)
                if shape == "one_reader":
                    if start <= 0:
                        sys.exit(
                            f"{case}: {result}: the load stands in the entry block, so it runs on every "
                            "path into the segment even though only one reader wants it"
                        )
                    if not any(BRANCH.match(line) for line in lines[:start]):
                        sys.exit(
                            f"{case}: {result}: no conditional branch precedes the load's block, so the "
                            "pin no longer has a path that skips the read"
                        )
                    if any(not start < line < end for line in consumers):
                        sys.exit(
                            f"{case}: {result}: a reader stands outside the load's block, so this is no "
                            "longer the one-reader shape the rule is about"
                        )
                elif shape == "loop":
                    if start <= 0:
                        sys.exit(
                            f"{case}: {result}: the load stands in the entry block, so it runs once per "
                            "drive instead of once per loop entry"
                        )
                    head = preheader_head(lines, index)
                    if head is None:
                        sys.exit(
                            f"{case}: {result}: the load's block is not a loop preheader, so the load is "
                            "not hoisted out of the loop"
                        )
                    if any(start < line < end for line in consumers):
                        sys.exit(
                            f"{case}: {result}: a reader stands in the preheader, so the case no longer "
                            "pins the hoisted shape"
                        )
                    head_line = next(
                        (
                            at
                            for at in range(index + 1, len(lines))
                            if lines[at].strip().startswith(head + ":")
                        ),
                        None,
                    )
                    if head_line is None or any(line < head_line for line in consumers):
                        sys.exit(
                            f"{case}: {result}: a reader stands before the loop head, so the preheader "
                            "load has not run on that path"
                        )
            if shape == "per_arm":
                blocks = {block_span(lines, index)[0] for _, index in loads}
                if len(blocks) != len(loads):
                    sys.exit(
                        f"{case}: the {len(loads)} loads stand in {len(blocks)} block(s), one arm's "
                        "load is serving the other arm's readers"
                    )
            print(
                f"{case}: payload_loads={len(loads)} readers={expected[0][0]} "
                f"anchor_kind={events[0].group(3)} pointer={sorted(pointers)[0]}"
            )
            continue

        # Frame gear: the value crosses a suspension, so the readers share a frame slot.
        got = sorted((int(event.group(4)), int(event.group(5))) for event in events)
        if got != sorted(expected):
            sys.exit(f"{case}: frame-slot load (uses, loads) lines {got}, expected {sorted(expected)}")
        fields = field_access(body)
        candidates = {
            field: access for field, access in fields.items() if len(access[0]) == 1 and len(access[1]) > 0
        }
        if len(candidates) != len(expected):
            sys.exit(
                f"{case}: {len(candidates)} frame field(s) are stored once and loaded, expected "
                f"{len(expected)}: {sorted(candidates)}: every resume-value-load line needs exactly one slot"
            )
        counts = sorted(len(access[1]) for access in candidates.values())
        if counts != sorted(loads for _, loads in expected):
            sys.exit(
                f"{case}: the IR loads the resume slot(s) {counts} time(s), the log says "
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
        shape_text = ",".join(f"{field}:{len(candidates[field][1])}" for field in sorted(candidates))
        print(f"{case}: slot_loads={shape_text} blocks={','.join(blocks)} anchor_kinds={sorted(anchor_kinds)}")
        if shape == "preheader" and not preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is not a loop preheader")
        if shape == "reader" and preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is a loop preheader, expected a reader position")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
