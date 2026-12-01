#!/usr/bin/env python3
"""Check that a single-store local's same-segment loads share one load.

A local's user loads are not a single-write slot: the pass's load grouping engine cannot place
them, and a later load used to stand at every read. The narrow forwarding rule accepts one direct
store, at least two direct loads, one ordinary body, and one segment that reaches the surviving
load; every store in the interval must have a destination other than the local, and a call or an
unmodeled memory write keeps the per-load shape. The surviving load is the first load after the
store, and every later load is redirected to it.

The observable is the pre-optimization IR. `alloc-two-reads-same-segment` has one store and two
loads in one segment; it must carry one load whose result serves both readers. The store-between
pin writes the local a second time, and the call-between pin puts an ordinary call between the
loads; both must keep two loads. The runtime assertions pass on either load count, which is why the
IR is read at all.

Usage:
    python3 work/tools/gates/check-alloc-load.py [run-dir]

The optional run directory is a previous `run_pins` output; without it the gate compiles the pins.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-alloc-load"
# (case, surviving loads, stores, the counterexample's interval check)
CASES = (
    ("alloc-two-reads-same-segment", 1, 1, None),
    ("alloc-two-reads-store-between", 2, 2, "store"),
    ("alloc-two-reads-call-between", 2, 1, "call"),
)
VALUE = r"%[-A-Za-z$._0-9]+"
ALLOCA = re.compile(r"^\s*(" + VALUE + r")\s*=\s*alloca\b")
LOAD = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load\b[^\n]*\bptr\s+(" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*\bptr\s+(" + VALUE + r")")
PLACEMENT = re.compile(r"alloc-placement: total=(\d+) stack=(\d+) frame=(\d+)")


def function_body(ir: str, symbol: str) -> str:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        sys.exit(f"missing worker symbol {symbol}: the module or the case name changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def load_use_count(body: str, load_line: str) -> int:
    """How many instructions name the value the load defines (the load's own line excluded)."""
    result = load_line.split("=", 1)[0].strip()
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return sum(1 for line in body.splitlines() if re.search(pattern, line) and line.strip() != load_line.strip())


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


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins(tuple(case for case, _, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    for case, want_loads, want_stores, interval in CASES:
        ir_path = run.run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing pre-optimization module {ir_path}")
        body = function_body(ir_path.read_text(errors="replace"), f"{case}.worker")
        allocas, loads_by, stores_by = scan_accesses(body)
        candidates = [name for name in allocas if loads_by.get(name)]
        if len(candidates) != 1:
            sys.exit(f"{case}: expected one loaded local alloca, found {sorted(candidates)}")
        name = candidates[0]
        loads = loads_by[name]
        stores = stores_by.get(name, [])
        if len(loads) != want_loads:
            sys.exit(
                f"{case}: the alloc {name} carries {len(loads)} loads; "
                f"the {interval or 'positive'} shape must carry {want_loads}"
            )
        if len(stores) != want_stores:
            sys.exit(f"{case}: the alloc {name} has {len(stores)} stores; the pin has {want_stores}")
        if want_loads == 1:
            uses = load_use_count(body, body.splitlines()[loads[0][1]])
            if uses != 2:
                sys.exit(f"{case}: the surviving load {loads[0][0]} serves {uses} readers; the pin has two")
        elif interval == "store":
            first, second = loads[0][1], loads[1][1]
            if not any(first < index < second for index in stores):
                sys.exit(f"{case}: no store stands between the two loads")
        elif interval == "call":
            first, second = loads[0][1], loads[1][1]
            lines = body.splitlines()
            if not any(first < index < second and "call " in line and "tick" in line for index, line in enumerate(lines)):
                sys.exit(f"{case}: no call stands between the two loads")
        log_path = run.run_dir / f"t_{case}.c.log"
        if not log_path.is_file():
            sys.exit(f"missing compile log {log_path}")
        placement = PLACEMENT.search(log_path.read_text(errors="replace"))
        if placement is None:
            sys.exit(f"{case}: missing alloc-placement line: the stack count is the other half of the pin")
        total, stack, frame = (int(placement.group(index)) for index in (1, 2, 3))
        if (total, stack, frame) != (1, 1, 0):
            sys.exit(f"{case}: alloc placement changed: total={total} stack={stack} frame={frame}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
