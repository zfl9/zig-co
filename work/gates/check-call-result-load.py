#!/usr/bin/env python3
"""Check where call results are stored and read back.

The callee writes through the result pointer supplied at the call and the caller reads that storage
through grouped loads. Stack and frame placements share one rule (earliest reaching anchor, cycle
preheader, or per-reader load); a `.direct` delegated result emits no caller-side load. The gate
reads pre-optimization IR and `call-result-load` count lines of the pins, finds result storage
structurally from the callee call's pointer arguments, and requires every pinned load to be read.
It inspects only the pins and compares line order within one straight-line region, not full
dominance.

Usage:
    python3 work/gates/check-call-result-load.py [run-dir]
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    cancel_guard_targets,
    reachable_blocks,
)
from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-call-result-load"
# case, the (readers, loads) pair its counted line has to report, the anchor kind that line names, and
# the shape whose position the gate also pins: `shared` (one load for several readers), `per_arm`
# (one load per arm block), `one_reader` (the load lives in the reader's arm), `loop` (the load is
# hoisted to the loop's preheader), `split_body` (a block reader and its parent reader keep their
# own loads in distinct blocks), `two_loops` (one preheader load for two loops behind the call),
# `branch` (one load in front of a conditional for two loops the branch opens), `delivery` (one
# load at the call's resume point for a block whose `break` bypasses its reader).
CASES = (
    ("zfn-call-result-load-same-segment", (2, 1), "body_first", "shared"),
    ("zfn-call-result-load-if-arms", (2, 2), "def_reader", "per_arm"),
    ("zfn-call-result-load-frame", (2, 1), "body_first", "shared"),
    ("zfn-call-result-load-one-reader", (1, 1), "def_reader", "one_reader"),
    ("zfn-call-result-load-loop", (1, 1), "cycle_container", "loop"),
    ("zfn-call-result-load-loop-resume", (2, 2), "continuation", "loop_refused"),
    ("zfn-call-result-load-dispatch", (3, 3), "def_reader", "per_reader"),
    ("zfn-call-result-load-labeled-block", (2, 1), "body_first", "shared"),
    ("zfn-call-result-load-labeled-block-break", (2, 1), "delivery", "delivery"),
    ("zfn-call-result-load-parent-arm", (3, 1), "body_first", "shared"),
    ("zfn-call-result-load-parent-loop", (2, 1), "body_first", "shared"),
    ("zfn-call-result-load-two-loops", (2, 1), "cycle_container", "two_loops"),
    ("zfn-call-result-load-two-loops-skippable", (2, 1), "branch", "branch"),
    ("cancel-cleanup-call-result-arm-reads", (4, 4), "continuation", "per_arm"),
    ("cancel-cleanup-call-result-inner-loop", (2, 2), "cycle_container", "loop"),
)
ZERO_READER_CASES = ("zcall-result-no-reader",)
EVENT = re.compile(
    r"call-result-load: func=\d+ def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) readers=(\d+) loads=(\d+)"
)
VALUE = r"%[-A-Za-z$._0-9]+"
CALL = re.compile(r"^\s*(?:" + VALUE + r" = )?call [^@\n]*@([^\s(]+)\(([^)]*)\)")
LOAD = re.compile(r"^\s*(" + VALUE + r") = load (i8|" + VALUE + r"|[^,\n]*), ptr (" + VALUE + r")")
ARG = re.compile(r"ptr (?:[a-z0-9]+(?:\([0-9]+\))? )*(" + VALUE + r")")
GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds (.*?), ptr (" + VALUE + r")((?:, i32 \d+)*)$"
)
LABEL = re.compile(r"^[A-Za-z0-9_.$]+:$|^[A-Za-z0-9_.$]+:.*$")
BRANCH = re.compile(r"^\s*(?:br i1 |switch )")
SWITCH = re.compile(r"^\s*switch ")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def parameter_names(define_line: str) -> list[str]:
    """Return the LLVM parameter names of one `define` line in order."""
    start = define_line.find("(")
    end = define_line.rfind(")")
    if start < 0 or end <= start:
        sys.exit(f"malformed function definition line: {define_line[:80]}")
    entries: list[str] = []
    depth = 0
    part = ""
    for char in define_line[start + 1:end]:
        if char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
        if char == "," and depth == 0:
            entries.append(part.strip())
            part = ""
        else:
            part += char
    if part.strip():
        entries.append(part.strip())
    names: list[str] = []
    for entry in entries:
        match = re.search(r"(%[-A-Za-z$._0-9]+)\s*$", entry)
        if match is None:
            sys.exit(f"parameter has no value name: {entry[:80]}")
        names.append(match.group(1))
    return names


def result_pointer_param(define_line: str, symbol: str) -> str:
    """The hidden result pointer is the second-to-last parameter; `params` follows it."""
    params = parameter_names(define_line)
    if len(params) < 4:
        sys.exit(f"{symbol}: lowered zfn signature has only {len(params)} parameter(s): {define_line[:120]}")
    return params[-2]


def storage_keys(body: str) -> dict[str, str]:
    """Map each pointer value to what it names, so a re-derived pointer compares equal.

    A `getelementptr` names storage by its element type, its base and its index list; anything else
    (an alloca, an argument, a load) names itself. Folding the chain makes the callee's result
    pointer and the prologue's read pointer compare equal when they name the same field.
    """
    facts: dict[str, tuple[str, str, str]] = {}
    for line in body.splitlines():
        # A `!dbg` suffix on a `getelementptr` is provenance, not part of the address it computes.
        fact = GEP.match(line.split(", !dbg !")[0])
        if fact is not None:
            facts[fact.group(1)] = (fact.group(2).strip(), fact.group(3), fact.group(4))

    def resolve(value: str, chain: tuple[str, ...] = ()) -> str:
        fact = facts.get(value)
        if fact is None:
            return value
        if value in chain:
            sys.exit(f"the IR has a cyclic getelementptr chain at {value}: the module is malformed")
        element, base, indices = fact
        return f"gep({element}, {resolve(base, chain + (value,))}, {indices})"

    return {value: resolve(value) for value in facts}


def result_storage(body: str, case: str) -> str:
    """What the callee writes a call result through.

    The call hands the callee the result pointer (`Emitter.callResultLocation` builds it last), so
    the pointer argument of the call to the pin's own `child` that the caller loads through is that
    storage -- the caller's reads are what makes it the result rather than another argument.
    """
    keys = storage_keys(body)
    loaded = {
        keys.get(fact.group(3), fact.group(3))
        for line in body.splitlines()
        if (fact := LOAD.match(line)) is not None
    }
    call = None
    for line in body.splitlines():
        fact = CALL.match(line)
        if fact is not None and fact.group(1) == f"{case}.child":
            call = fact
            break
    if call is None:
        sys.exit(f"{case}: no call to {case}.child in the caller's body: the case shape changed")
    arguments = [keys.get(match.group(1), match.group(1)) for match in ARG.finditer(call.group(2))]
    loaded_arguments = [argument for argument in arguments if argument in loaded]
    if len(loaded_arguments) != 1:
        sys.exit(
            f"{case}: the child call has {len(loaded_arguments)} loaded pointer argument(s) "
            f"({', '.join(loaded_arguments)}): the result pointer is not the one storage the caller "
            "reads back"
        )
    return loaded_arguments[0]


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


def block_of_line(lines: list[str], index: int) -> str:
    """The name of the basic block that holds `index`."""
    start, _ = block_span(lines, index)
    return lines[start].split(":", 1)[0].strip()


def is_backedge_phi_incoming(lines: list[str], line_index: int, result: str, load_line: int) -> bool:
    """Whether `line_index` is a phi whose incoming names `result` from the load's own block.

    A loop head appears textually before a back-edge load, so its phi naming that load is not a
    reader laid down before the load executes: the predecessor branch consumes the value after the
    load runs.
    """
    line = lines[line_index]
    if re.match(r"^\s*" + VALUE + r"\s*=\s*phi\b", line) is None:
        return False
    load_block = block_of_line(lines, load_line)
    incoming = re.compile(
        r"\[\s*" + re.escape(result) + r"\s*,\s*%" + re.escape(load_block) + r"\s*\]"
    )
    return incoming.search(line) is not None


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


def enclosing_loop(lines: list[str], consumers: list[int]) -> tuple[int, int] | None:
    """The narrowest back edge that encloses every consumer, as (head line, branch line).

    A back edge is a branch to a label the branch is laid after; the interval between the label and
    the branch is the loop. The narrowest such interval is the innermost loop holding the readers:
    an outer state-machine edge can enclose the same lines, and a load hoisted in front of the loop
    must not be able to borrow that wider interval.
    """
    labels: dict[str, int] = {}
    for at, line in enumerate(lines):
        if LABEL.match(line) is not None and line.strip().endswith(":"):
            labels[line.strip()[:-1]] = at
    best: tuple[int, int] | None = None
    for at, line in enumerate(lines):
        if not re.match(r"^\s*br ", line):
            continue
        for target in re.findall(r"label %([-A-Za-z$._0-9]+)", line):
            head = labels.get(target)
            if head is None or head >= at:
                continue
            if not all(head < consumer < at for consumer in consumers):
                continue
            if best is None or at - head < best[1] - best[0]:
                best = (head, at)
    return best


def inside_loop(lines: list[str], index: int, consumers: list[int]) -> bool:
    """Whether the innermost loop holding the readers also holds the load."""
    loop = enclosing_loop(lines, consumers)
    return loop is not None and loop[0] < index < loop[1]


def consumer_lines(body: str, result: str) -> list[int]:
    """The line indexes that name `result`, excluding the load that defines it."""
    pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
    return [index for index, line in enumerate(body.splitlines()) if pattern.search(line)]


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-call-result-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
    else:
        pins = run_pins(tuple(case for case, *_ in CASES) + ZERO_READER_CASES, RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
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

        # The pin's measured definition is the one with two readers; a second zcall in the frame pin
        # has one reader of its own, so the pair cannot be selected by "the only line".
        events = [event for event in EVENT.finditer(log) if int(event.group(4)) == expected[0]]
        if len(events) != 1:
            sys.exit(
                f"{case}: {len(events)} call-result-load line(s) with readers={expected[0]}, expected "
                "1: either the placement stopped being counted, or the pin's reader count changed"
            )
        event = events[0]
        kind = event.group(3)
        if kind != kind_wanted:
            sys.exit(
                f"{case}: {event.group(0)}: anchor_kind={kind}, expected {kind_wanted}: a shared "
                "call-result load is not anchored at a reader"
            )
        if int(event.group(5)) != expected[1]:
            sys.exit(
                f"{case}: {event.group(0)}: loads={event.group(5)}, expected {expected[1]}"
            )
        if int(event.group(2)) <= int(event.group(1)):
            sys.exit(
                f"{case}: {event.group(0)}: the anchor is not behind the call site, so the load can "
                "run before the callee wrote the result"
            )

        storage = result_storage(body, case)
        keys = storage_keys(body)
        lines = body.splitlines()
        loads = [
            (fact.group(1), index)
            for index, line in enumerate(lines)
            if (fact := LOAD.match(line)) is not None
            and keys.get(fact.group(3), fact.group(3)) == storage
        ]
        consumers_of = {
            result: [line for line in consumer_lines(body, result) if line != index]
            for result, index in loads
        }
        if len(loads) != expected[1]:
            sys.exit(
                f"{case}: the IR loads the result storage {len(loads)} time(s), the log says "
                f"{expected[1]}: the count line and the body disagree"
            )
        for result, index in loads:
            if not load_result_is_read(body, result):
                sys.exit(
                    f"{case}: {result}: the load is read by nothing, so the reader it was hung for "
                    "was re-pointed by an earlier rewrite"
                )
            consumers = consumers_of[result]
            if any(
                line < index and not is_backedge_phi_incoming(lines, line, result, index)
                for line in consumers
            ):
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
            elif shape == "loop_refused":
                if not inside_loop(lines, index, consumers):
                    sys.exit(
                        f"{case}: {result}: no back edge encloses the load and its readers, so the "
                        "load is not inside the loop (the preheader guard was relaxed past a root "
                        "that stands inside the container)"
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
            elif shape == "two_loops":
                # Two sequential, unconditional loops read the result once each. The first loop's
                # preheader dominates the second, so the merge after the preheader step has to fold
                # the second group into the first; asserting the two readers sit in two different
                # loops keeps the pin from passing on a single iteration body.
                if start <= 0:
                    sys.exit(
                        f"{case}: {result}: the load stands in the entry block, so it is not on a "
                        "loop preheader"
                    )
                if preheader_head(lines, index) is None:
                    sys.exit(
                        f"{case}: {result}: the load's block is not a loop preheader, so the two "
                        "loops did not merge into it"
                    )
                if len(consumers) < 2:
                    sys.exit(
                        f"{case}: {result}: the call-result load has {len(consumers)} reader(s), "
                        "so one loop kept its own load"
                    )
                loops = {enclosing_loop(lines, [line]) for line in consumers}
                if None in loops or len(loops) != 2:
                    sys.exit(
                        f"{case}: {result}: the readers are in {len(loops)} loop(s), expected two "
                        "sequential loops sharing the load"
                    )
            elif shape == "branch":
                # The first loop stands behind a braced `if` arm, so the two preheaders cannot share
                # a group; the conditional branch above the arm dominates both loops, and the taken
                # path reads both groups, so one load in front of the branch serves them. The load
                # must not be a preheader, and both readers must sit in loops the branch opens.
                if start <= 0:
                    sys.exit(
                        f"{case}: {result}: the load stands in the entry block, so it is not in "
                        "front of a conditional branch"
                    )
                if preheader_head(lines, index) is not None:
                    sys.exit(
                        f"{case}: {result}: the load's block is a loop preheader, so the readers "
                        "still took the preheader answer instead of the branch"
                    )
                terminator = ""
                for entry in reversed(lines[start:end]):
                    if entry.strip():
                        terminator = entry.strip()
                        break
                if not terminator.startswith("br i1"):
                    sys.exit(
                        f"{case}: {result} stands in front of `{terminator[:60]}`, not of a "
                        "conditional branch: the anchor moved off the branch"
                    )
                loops = {enclosing_loop(lines, [line]) for line in consumers}
                if None in loops or len(loops) != 2:
                    sys.exit(
                        f"{case}: {result}: the readers are in {len(loops)} loop(s), expected the "
                        "two loops the branch opens"
                    )
            elif shape == "delivery":
                # The readers sit in bodies no single preheader covers -- a block whose `break`
                # bypasses its reader -- so the one load the case pins rides at the call's resume
                # point: not on a preheader, and reaching every reader from its own block.
                if start <= 0:
                    sys.exit(
                        f"{case}: {result}: the load stands in the entry block, so it is not at the "
                        "call's resume point"
                    )
                if preheader_head(lines, index) is not None:
                    sys.exit(
                        f"{case}: {result}: the load's block is a loop preheader, so the readers "
                        "still took the preheader answer instead of the delivery point"
                    )
                read_blocks = {block_of_line(lines, line) for line in consumers}
                if len(read_blocks) < 2:
                    sys.exit(
                        f"{case}: {result} is read in one block, so it is not the shared load the "
                        "delivery point exists for"
                    )
                reachable = reachable_blocks(lines, block_of_line(lines, index))
                missed = sorted(read_blocks - reachable - {block_of_line(lines, index)})
                if missed:
                    sys.exit(
                        f"{case}: {result} does not reach {missed} from its own block, so it cannot "
                        "be the load those readers share"
                    )
        if shape == "per_arm":
            blocks = {block_span(lines, index)[0] for _, index in loads}
            if len(blocks) != len(loads):
                sys.exit(
                    f"{case}: the {len(loads)} loads stand in {len(blocks)} block(s), one arm's "
                    "load is serving the other arm's readers"
                )
        if shape == "split_body":
            blocks = {block_span(lines, index)[0] for _, index in loads}
            if len(blocks) != len(loads):
                sys.exit(
                    f"{case}: the {len(loads)} loads stand in {len(blocks)} block(s), so the "
                    "block reader and its parent reader no longer keep separate loads"
                )
        print(
            f"{case}: call_result_loads={len(loads)} readers={expected[0]} "
            f"anchor_kind={kind} storage={storage}"
        )
    for case in ZERO_READER_CASES:
        ir_path = run_dir / f"t_{case}.pre.ll"
        log_path = run_dir / f"t_{case}.c.log"
        if not ir_path.is_file() or not log_path.is_file():
            sys.exit(f"missing IR or compile log for {case}: the no-reader pin did not run")
        ir = ir_path.read_text(errors="replace")
        log = log_path.read_text(errors="replace")
        if EVENT.search(log) is not None:
            sys.exit(f"{case}: a no-reader call result printed a call-result-load line")
        worker = function_body(ir, f"{case}.worker")
        callee = function_body(ir, f"{case}.produce")
        if worker is None or callee is None:
            sys.exit(f"{case}: missing worker or produce body in the pre-opt module")
        callee_define = next(
            (line for line in ir.splitlines() if re.search(r"^define .*@" + re.escape(f"{case}.produce") + r"\(", line)),
            None,
        )
        if callee_define is None:
            sys.exit(f"{case}: missing produce definition line in the pre-opt module")
        result_param = result_pointer_param(callee_define, f"{case}.produce")
        slot = re.search(r"^\s*(%[-A-Za-z$._0-9]+) = alloca \[8 x i8\], align 8$", worker, re.M)
        if slot is None:
            sys.exit(f"{case}: the worker has no 8-byte align-8 shared stack slot for the u64 result")
        slot_value = slot.group(1)
        call_line = next((line for line in worker.splitlines() if f"@{case}.produce(" in line), None)
        if call_line is None:
            sys.exit(f"{case}: the worker no longer calls produce")
        parsed = CALL.match(call_line)
        if parsed is None:
            sys.exit(f"{case}: the produce call line no longer matches the call shape: {call_line.strip()}")
        args = [match.group(1) for match in ARG.finditer(parsed.group(2))]
        if not any(re.search(r"(?:^|\s)" + re.escape(slot_value) + r"(?:[\s,]|$)", arg) for arg in args):
            sys.exit(f"{case}: the callee call does not receive the shared stack slot pointer")
        if re.search(r"\bload [^\n]*ptr " + re.escape(slot_value) + r"\b", worker):
            sys.exit(f"{case}: a load reads the shared slot even though the result has no reader")
        if not re.search(r"store i64 [^\n]*ptr " + re.escape(result_param) + r", align 8", callee):
            sys.exit(
                f"{case}: the callee does not store its u64 result through the aligned result "
                f"pointer {result_param}"
            )
        print(
            f"{case}: no_reader slot={slot_value} bytes=8 align=8 call_arg=ok "
            f"result_param={result_param} callee_store_align=8"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
