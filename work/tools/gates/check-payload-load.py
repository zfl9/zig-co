#!/usr/bin/env python3
"""Check where the lowering places a directly placed resume value's payload load.

A `@yield` whose readers all run in the segment the driver wrote the `.resuming` payload for keeps
the value in the payload: no frame slot, no save, and each reader reads the payload through a load.
The load used to sit at every reader, so one value cost one load per reader. It is now grouped like
a slot's: one load at the earliest anchor that reaches its readers (the same body, a dominating
block, or an ancestor body), one per cycle container's preheader when
the body repeats inside one drive, and one per reader when no shared anchor orders them (the two arms
of an `if` run on separate paths, so each arm keeps its own load).

The per-reader shape is not an error: it is the shape the grouping refuses to share, and the
`resume-value-load` line reports it, so a definition whose readers no anchor serves reads as `loads`
equal to `uses` rather than as a silent zero.

This gate reads the pre-optimization IR of the corpus cases plus the `resume-value-load` lines of
their compile logs:

  * two readers in one segment: one payload load for both, at the earlier reader;
  * two readers in the two arms of an `if`: one load per arm, each in the arm's block. A shared
    anchor would have to stand at or before the branch, which is the trade `closed-issues.md`
    records as not taken;
  * one reader inside an `if` arm: the reader is the anchor, so the load lives in the arm. An entry
    anchor would run it on the path that does not read the value;
  * one reader inside a loop body: the load is hoisted to the loop's preheader, one per loop entry
    instead of once per iteration.

The payload pointer is found structurally: a `getelementptr` into the task's `.resuming` union, whose
own base is a `getelementptr` into the task parameter. The count of loads through it must equal the
`loads` the count line reports, every one of those loads must be read by another instruction (a load
nobody reads is what a reader re-pointed by another rewrite leaves behind), and each reader must be
laid down after the load -- the load has to run first, which is the whole claim of the shared
anchor.

Blind spots, by construction:
  * the payload pointer test keys on the union type name the task layout gives it, so a case whose
    task is spelled differently keeps no pointer and the gate reports the shape change;
  * the order check compares line indexes, which is emission order for one straight-line region: a
    load placed in an earlier block after the readers' block would pass, so the gate pins the count
    and the reachability the lowering has to prove, not dominance itself;
  * only the pins are read, so another corpus case may spend more loads without failing here.

Usage:
    python3 work/tools/gates/check-payload-load.py [run-dir]

With no argument the pins are run through the corpus engine; `run-dir` reads an existing run (the
teeth sweep doctors one to show the gate goes red).
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-payload-load"
# case, the (uses, loads) pair its one `resume-value-load` line has to report, the anchor kind that
# line names, and the shape whose position the gate also pins: `shared` (one load for several
# readers), `per_arm` (one load per arm block), `one_reader` (the load lives in the reader's arm),
# `loop` (the load is hoisted to the loop's preheader).
CASES = (
    ("zfn-payload-load-same-segment", (2, 1), "body_first", "shared"),
    ("zfn-payload-load-if-arms", (2, 2), "def_reader", "per_arm"),
    ("zfn-payload-load-one-reader", (1, 1), "def_reader", "one_reader"),
    ("zfn-payload-load-loop", (1, 1), "container", "loop"),
)
EVENT = re.compile(
    r"resume-value-load: def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) uses=(\d+) loads=(\d+)"
)
VALUE = r"%[-A-Za-z$._0-9]+"
GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds (.*?), ptr (" + VALUE + r"), i32 0, i32 (\d+)$"
)
LOAD = re.compile(r"^\s*(" + VALUE + r") = load (i8|" + VALUE + r"|[^,\n]*), ptr (" + VALUE + r")")
LABEL = re.compile(r"^[A-Za-z0-9_.$]+:$|^[A-Za-z0-9_.$]+:.*$")
BRANCH = re.compile(r"^\s*(?:br i1 |switch )")
TASK_UNION = re.compile(r'^%"[^"]*__union_\d+"$')
TASK = re.compile(r'^%".*Task\(.*\)"$')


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


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-payload-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
    else:
        pins = run_pins(tuple(case for case, *_ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run_dir = pins.run_dir
    for case, expected, kind_wanted, shape in CASES:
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
        if len(events) != 1:
            sys.exit(
                f"{case}: {len(events)} resume-value-load line(s), expected 1: either the direct "
                "placement stopped being counted, or the case gained a second resume value"
            )
        event = events[0]
        kind = event.group(3)
        if kind != kind_wanted:
            sys.exit(
                f"{case}: {event.group(0)}: anchor_kind={kind}, expected {kind_wanted}"
            )
        got = (int(event.group(4)), int(event.group(5)))
        if got != expected:
            sys.exit(f"{case}: {event.group(0)}: (uses, loads)={got}, expected {expected}")
        if int(event.group(2)) <= int(event.group(1)):
            sys.exit(
                f"{case}: {event.group(0)}: the anchor is not behind the yield, so the load can read "
                "the payload the previous dispatch wrote"
            )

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
        if len(loads) != expected[1]:
            sys.exit(
                f"{case}: the IR loads the payload {len(loads)} time(s), the log says {expected[1]}: "
                "the count line and the body disagree"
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
            f"{case}: payload_loads={len(loads)} readers={expected[0]} "
            f"anchor_kind={kind} pointer={sorted(pointers)[0]}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
