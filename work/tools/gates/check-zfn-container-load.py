#!/usr/bin/env python3
"""Check that a value container's same-body readers share one slot load.

A value container's result is written at every `br` that delivers into it, so its readers cannot use
the single-write preheader grouping that serves parameters, spilled values and call results. The
placement used to read the container's slot once per reader, which is the shortest live range and
the most loads. The stack shape now groups the readers of one ordinary body: when every delivery
stands before the earliest reader, one load at that reader runs after a delivery on every path that
reaches the body and serves every reader.

The only observable is the pre-optimization IR. `zfn-value-container-two-reads` has one stack
container written by two `br`s before the join and read twice after it; the gate requires the
container alloca to carry one load, that load's result to have both readers, and the placement event
to keep the `stack=1` count. A fall back to per-reader placement would leave two loads and pass every
runtime assertion in the case, which is why the IR is read at all.

Usage:
    python3 work/tools/gates/check-zfn-container-load.py [run-dir]

The optional run directory is a previous `run_pins` output; without it the gate compiles the pin.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zfn-container-load"
CASE = "zfn-value-container-two-reads"
VALUE = r"%[-A-Za-z$._0-9]+"
ALLOCA = re.compile(r"^\s*(" + VALUE + r")\s*=\s*alloca\b")
LOAD = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load\b[^\n]*\bptr\s+(" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*\bptr\s+(" + VALUE + r")")
PLACEMENT = re.compile(
    r"value-container-placement: total=(\d+) stack=(\d+) frame=(\d+) "
    r"stack_bytes=(\d+) frame_bytes=(\d+)"
)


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


def main(run_dir: str | None) -> int:
    if run_dir is None:
        pins = run_pins((CASE,), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run = pins
    else:
        run = Pins(run_dir=Path(run_dir), rc=0, output="")
    ir_path = run.run_dir / f"t_{CASE}.pre.ll"
    if not ir_path.is_file():
        sys.exit(f"missing pre-optimization module {ir_path}")
    log_path = run.run_dir / f"t_{CASE}.c.log"
    if not log_path.is_file():
        sys.exit(f"missing compile log {log_path}")
    body = function_body(ir_path.read_text(errors="replace"), f"{CASE}.worker")

    allocas: dict[str, int] = {}
    stores: dict[str, int] = {}
    loads: list[tuple[str, str, int]] = []
    for index, line in enumerate(body.splitlines()):
        alloc = ALLOCA.match(line)
        if alloc is not None:
            allocas[alloc.group(1)] = index
            continue
        store = STORE.match(line)
        if store is not None and store.group(1) in allocas:
            stores[store.group(1)] = stores.get(store.group(1), 0) + 1
            continue
        load = LOAD.match(line)
        if load is not None and load.group(2) in allocas:
            loads.append((load.group(1), load.group(2), index))

    candidates = [name for name in allocas if stores.get(name, 0) >= 2]
    if not candidates:
        sys.exit("no value-container alloca with two deliveries: the pin no longer reaches the shape")
    if len(candidates) != 1:
        sys.exit(f"expected one multi-delivery container alloca, found {sorted(candidates)}")
    name = candidates[0]
    container_loads = [load for load in loads if load[1] == name]
    if len(container_loads) != 1:
        sys.exit(
            f"the container alloca {name} carries {len(container_loads)} loads; "
            "the same-body readers must share one"
        )
    result, _, load_index = container_loads[0]
    uses = load_use_count(body, body.splitlines()[load_index])
    if uses != 2:
        sys.exit(f"the shared load {result} serves {uses} readers; the pin has two")

    placement = PLACEMENT.search(log_path.read_text(errors="replace"))
    if placement is None:
        sys.exit("missing value-container-placement line: the placement count is the other half of the pin")
    total, stack, frame = (int(placement.group(index)) for index in (1, 2, 3))
    if (total, stack, frame) != (1, 1, 0):
        sys.exit(f"value-container placement changed: total={total} stack={stack} frame={frame}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1] if len(sys.argv) > 1 else None))
