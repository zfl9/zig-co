#!/usr/bin/env python3
"""Check where the lowering places the load that reads a call result back.

A call result has no register: the callee writes it through the result pointer the call hands it, and
every reader reads that storage back. The read used to sit at every reader, so one result cost one
load per reader. The storage is filled before the caller resumes -- at the callee's `ret`, which runs
inside the drive that returns the value -- so a load may stand anywhere behind the continuation that
serves every reader, and the `call-result-load` line reports which shape a definition took.

Three pins, one per placement gear:

  * `zfn-call-result-load-same-segment`: two readers in the straight-line segment behind the call, so
    the entry-zone alloca is the storage and one load at the segment's entry serves both;
  * `zfn-call-result-load-if-arms`: two readers in the two arms of an `if`, which no reader anchor can
    order against each other -- only the segment entry dominates both;
  * `zfn-call-result-load-frame`: a second `zcall` separates the result from its readers, so the slot
    is a `call_result` frame field and the reads are grouped like a spilled register value's;
  * `zfn-call-result-load-one-reader`: one reader, inside an `if` arm. Nothing can be shared, so the
    reader itself is the anchor and the load lives in the arm -- an entry anchor would run it on the
    path that does not read the value. The case pins "the load sits in a block behind a conditional
    branch, with nothing left in front of the reader".

The storage is found structurally: the child call's pointer arguments are scanned for the one the
caller loads through, and that argument's storage is the result pointer the callee writes -- its
loads must equal the count line. Storage is compared by what a pointer names, not by its SSA name: a
frame field's pointer is re-derived per drive, so the callee is handed a fresh `getelementptr` while
the reads use the one the prologue issued, and both name the same field. The count of those loads has
to match `loads`, every one of them has to be read by another instruction (a load nobody reads is
what a reader re-pointed by another rewrite leaves behind), and each consumer has to be laid down
after the load.

Blind spots, by construction:
  * the argument list is read as the callee's own call line spells it, so a pin whose call passes its
    result through a thunk or whose result pointer is spelled differently reports the shape change;
  * the order check compares line indexes, which is emission order for one straight-line region: a
    load placed in an earlier block after the readers' block would pass, so the gate pins the count
    and the reachability the lowering has to prove, not dominance itself;
  * only the three pins are read, so another corpus case may spend more loads without failing here.

Usage:
    python3 work/tools/gates/check-call-result-load.py [run-dir]

With no argument the pins are run through the corpus engine; `run-dir` reads an existing run (the
teeth sweep doctors one to show the gate goes red).
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-call-result-load"
# case, the (uses, loads) pair its counted line has to report, the anchor kind that line names, and
# whether the load has to sit in the arm that reads it (the one-reader pin). The three multi-reader
# pins state the rule "one load serves both"; the single-reader pin states the other half: with
# nothing to share, the anchor is the reader, not the segment's entry.
CASES = (
    ("zfn-call-result-load-same-segment", (2, 1), "segment_entry", False),
    ("zfn-call-result-load-if-arms", (2, 1), "segment_entry", False),
    ("zfn-call-result-load-frame", (2, 1), "body_first", False),
    ("zfn-call-result-load-one-reader", (1, 1), "def_reader", True),
)
EVENT = re.compile(
    r"call-result-load: def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) uses=(\d+) loads=(\d+)"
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


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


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
        pins = run_pins(tuple(case for case, *_ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run_dir = pins.run_dir
    for case, expected, kind_wanted, lazy in CASES:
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
                f"{case}: {len(events)} call-result-load line(s) with uses={expected[0]}, expected "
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
            consumers = [line for line in consumer_lines(body, result) if line != index]
            if any(line < index for line in consumers):
                sys.exit(
                    f"{case}: {result}: a reader is laid down before the load, so the load does not "
                    "run on every path that reads it"
                )
            if not lazy:
                continue
            start, end = block_span(lines, index)
            if start <= 0:
                sys.exit(
                    f"{case}: {result}: the load stands in the entry block, so it runs on every path "
                    "into the segment even though only one reader wants it"
                )
            if not any(BRANCH.match(line) for line in lines[:start]):
                sys.exit(
                    f"{case}: {result}: no conditional branch precedes the load's block, so the pin "
                    "no longer has a path that skips the read"
                )
            if any(not start < line < end for line in consumers):
                sys.exit(
                    f"{case}: {result}: a reader stands outside the load's block, so this is no "
                    "longer the one-reader shape the rule is about"
                )
        print(
            f"{case}: call_result_loads={len(loads)} readers={expected[0]} "
            f"anchor_kind={kind} storage={storage}"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
