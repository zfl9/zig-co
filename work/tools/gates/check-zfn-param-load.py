#!/usr/bin/env python3
"""Check where the lowering places a user parameter's frame load.

The prologue used to load every stored parameter before dispatch, so a drive that never reads the
parameter still paid the load. The placement rule now has two shapes:

  * every reader is outside a loop: one shared field pointer in the prologue and one load at each
    reader; a reader-free drive pays nothing;
  * any reader is inside a loop: one prologue load, because a loop can re-enter a reader through its
    back edge and only the prologue dominates every entry.

This gate reads the pre-optimization IR of four corpus cases. `late_done` must have its load in the
final block; `sparse_read` and `loop_switch` must keep their single load in the entry block;
`both_mut` must have one load in each side's block. The cases also prove the parameter slot is read-only: a store through the
slot pointer would make later loads observe a different value than the prologue load did.

The frame slot is the first parameter slot. With one `u32` parameter the printed frame type has a
padding field after the `i8` program counter, so the slot is field 2 in the IR; the gate keys on that
field and a rename of the case or its worker fails the symbol lookup rather than passing silently.

Usage:
    python3 work/tools/gates/check-zfn-param-load.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zfn-param-load"
IR_ROOT = LOG_ROOT / "gate-zfn-param-load"
CASES = (
    ("zfn-param-late-done", "late"),
    ("zfn-param-sparse-read", "loop"),
    ("zfn-param-loop-switch", "loop"),
    ("zfn-param-both-mut", "both"),
)
VALUE = r"%[-A-Za-z$._0-9]+"
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
# The one-user-u32 frame prints the parameter after the pc and its padding field.
PARAM_GEP = re.compile(r"^\s*(" + VALUE + r") = getelementptr inbounds .*?, ptr (" + VALUE + r"), i32 0, i32 2$")
LOAD = re.compile(r"^\s*(" + VALUE + r") = load\b[^\n]*\bptr (" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def scan_param_access(body: str) -> tuple[list[tuple[str, str]], list[str]]:
    """The blocks of every load through field 2, and every store through it."""
    gepts: dict[str, str] = {}
    block = "?"
    for line in body.splitlines():
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        gep = PARAM_GEP.match(line)
        if gep is not None:
            gepts[gep.group(1)] = block
    loads: list[tuple[str, str]] = []
    stores: list[str] = []
    block = "?"
    for line in body.splitlines():
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        load = LOAD.match(line)
        if load is not None and load.group(2) in gepts:
            loads.append((block, line.strip()))
        store = STORE.match(line)
        if store is not None and store.group(1) in gepts:
            stores.append(line.strip())
    return loads, stores


def main() -> int:
    for case, shape in CASES:
        ir_path = IR_ROOT / f"{case}.ll"
        ir_path.parent.mkdir(parents=True, exist_ok=True)
        pins = run_pins(
            (case,),
            f"{RUN_ROOT}/{case}",
            extra_flags=f"--verbose-llvm-ir={ir_path}",
        )
        pins.require_pass()
        ir = ir_path.read_text(errors="replace")
        symbol = f"{case}.worker"
        body = function_body(ir, symbol)
        if body is None:
            sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")
        loads, stores = scan_param_access(body)
        if stores:
            sys.exit(f"{case} stores through the parameter slot: " + "; ".join(stores[:3]))
        blocks = [block for block, _ in loads]
        print(f"{case}: shape={shape} loads={len(loads)} blocks={','.join(blocks)}")
        if shape == "late":
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one load outside Entry, found {len(loads)} in {blocks}")
        elif shape == "loop":
            if len(loads) != 1 or blocks[0] != "Entry":
                sys.exit(f"{case}: expected one loop-shared load in Entry, found {len(loads)} in {blocks}")
        else:
            if len(loads) != 2 or "Entry" in blocks or len(set(blocks)) != 2:
                sys.exit(f"{case}: expected one load in each side block, found {len(loads)} in {blocks}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
