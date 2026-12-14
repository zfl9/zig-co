#!/usr/bin/env python3
"""Check that a direct zcall transfers its user parameters through the child frame, not the call.

A lowered zfn takes exactly the hidden quadruple (task, frame, result, params); its user parameters
live in the child frame's parameter section. `emitChildCall` writes them there before the continuation
label and the callee's prologue loads them back, so the call's argument list is the quadruple alone. The resume
edge enters at the label, so a reload of the stored values to fill user-argument positions would be
dead weight -- the backend's ABI narrowing drops those positions -- and only the pre-optimization IR
shows the loads. This gate pins both halves on one case: the callee body must load its parameters
from its own frame (the transfer is real, and that is the positive control), and the caller body must
never load through the child frame pointer it hands to the call (no reload).

Blind spots, by construction:
  * it watches one case, so a zcall shape only another program reaches is not covered;
  * it reads the pre-optimization IR by symbol name, so renaming the case or its functions fails the
    lookups instead of passing silently;
  * the derived-pointer walk follows `getelementptr`, `bitcast` and `addrspacecast` only; a reload
    that laundered the child frame pointer through memory or a `select` would pass. The case has no
    such shape, and the lowering builds none.

Usage:
    python3 work/gates/check-zcall-frame-transfer.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zcall-param-frame-transfer"
RUN_ROOT = "work/log/gate-zcall-frame-transfer"
# The IR is evidence of this run, so it lands in the gate's private root under work/log at a fixed
# name: the engine takes the path as a compiler flag before the run directory exists.
IR_PATH = LOG_ROOT / "gate-zcall-frame-transfer" / "ir.ll"

VALUE = r"%[-A-Za-z$._0-9]+"
DERIVED = re.compile(r"^\s*(" + VALUE + r") = (?:getelementptr|bitcast|addrspacecast)\b[^\n]*\bptr (" + VALUE + r")")
LOAD = re.compile(r"^\s*(" + VALUE + r") = load\b[^\n]*\bptr (" + VALUE + r")")


def paren_end(text: str, open_pos: int) -> int:
    """The index of the `)` that closes the `(` at `open_pos`, attributes included.

    A parameter list holds parenthesized attributes (`dereferenceable(32)`, `byval({ i8 })`), so the
    first `)` after the open paren is not the list's end; the depth is what says which one is.
    """
    depth = 0
    for pos in range(open_pos, len(text)):
        if text[pos] == "(":
            depth += 1
        elif text[pos] == ")":
            depth -= 1
            if depth == 0:
                return pos
    sys.exit("an unterminated parameter list in the IR: the file is truncated")


def define_params(ir: str, symbol: str) -> list[str] | None:
    """The `%value` of each parameter on the function's define line."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\(", ir, re.M)
    if match is None:
        return None
    open_pos = match.end() - 1
    end = paren_end(ir, open_pos)
    return re.findall(VALUE, ir[open_pos + 1:end])


def function_body(ir: str, symbol: str) -> str | None:
    """The text between a function's define line and its closing brace."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def call_arguments(body: str, symbol: str) -> list[list[str]]:
    """The value of each argument, for every direct call to `symbol` in `body`.

    An argument can be an SSA name or a literal (`null` for the empty stack-parameter tuple), so
    splitting on top-level commas and taking each part's last token covers both. Attributes sit
    between the type and the value inside an argument and never follow the value.
    """
    marker = f"@{symbol}("
    calls: list[list[str]] = []
    for line in body.splitlines():
        start = line.find(marker)
        if start < 0 or " = call " not in line:
            continue
        open_pos = start + len(marker) - 1
        end = paren_end(line, open_pos)
        text = line[open_pos + 1:end]
        parts: list[str] = []
        depth = 0
        part_start = 0
        for pos, char in enumerate(text):
            if char in "({[":
                depth += 1
            elif char in ")}]":
                depth -= 1
            elif char == "," and depth == 0:
                parts.append(text[part_start:pos].strip())
                part_start = pos + 1
        tail = text[part_start:].strip()
        if tail:
            parts.append(tail)
        calls.append([part.split()[-1] for part in parts if part])
    return calls


def derived_from(body: str, root: str) -> set[str]:
    """Every value in `body` reachable from `root` by a pointer-preserving derivation."""
    derived = {root}
    while True:
        grew = False
        for line in body.splitlines():
            match = DERIVED.match(line)
            if match is None or match.group(2) not in derived:
                continue
            if match.group(1) not in derived:
                derived.add(match.group(1))
                grew = True
        if not grew:
            return derived


def loads_through(body: str, pointers: set[str]) -> list[str]:
    """Every load whose pointer operand is one of `pointers`."""
    faults: list[str] = []
    for line in body.splitlines():
        match = LOAD.match(line)
        if match is not None and match.group(2) in pointers:
            faults.append(line.strip())
    return faults


def main() -> int:
    # The IR is written by a flag the engine passes through, so the run has to succeed before the
    # file exists at all; the case's own assertion proves the frame transfer still carries the value.
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((CASE,), RUN_ROOT, extra_flags=f"--verbose-llvm-ir={IR_PATH}")
    pins.require_pass()
    ir = IR_PATH.read_text(errors="replace")
    caller_symbol = f"{CASE}.caller"
    callee_symbol = f"{CASE}.callee"
    caller_body = function_body(ir, caller_symbol)
    callee_body = function_body(ir, callee_symbol)
    if caller_body is None or callee_body is None:
        sys.exit(f"missing the {caller_symbol}/{callee_symbol} definitions in {IR_PATH}: the case shape changed")
    callee_params = define_params(ir, callee_symbol)
    if callee_params is None:
        sys.exit(f"missing the {callee_symbol} parameter list in {IR_PATH}")
    # The ABI narrowing leaves the hidden quadruple alone; error tracing prepends one trace pointer,
    # so the same signature is four or five parameters. Anything else means the call stopped naming
    # the erased entry, which is the shape this gate is about.
    if len(callee_params) not in (4, 5):
        sys.exit(
            f"{callee_symbol} takes {len(callee_params)} parameters, expected the hidden quadruple "
            "(plus an optional trace pointer): the case or the zfn ABI changed"
        )
    calls = call_arguments(caller_body, callee_symbol)
    if len(calls) != 1:
        sys.exit(f"found {len(calls)} calls to {callee_symbol} in {caller_symbol}: the case shape changed")
    args = calls[0]
    if len(args) != len(callee_params):
        sys.exit(
            f"{caller_symbol} passes {len(args)} arguments to a {len(callee_params)}-parameter "
            f"{callee_symbol}: the call no longer matches the erased entry"
        )
    # The hidden quadruple is the tail of the parameter list (task, frame, result, params); the
    # frame is the third from the end, shared by both sides of the call.
    child_frame = args[-3]
    frame_loads = loads_through(callee_body, derived_from(callee_body, callee_params[-3]))
    if not frame_loads:
        sys.exit(
            f"{callee_symbol} never loads through its frame parameter: the parameter transfer is gone, "
            "so the caller side of this gate proves nothing"
        )
    faults = loads_through(caller_body, derived_from(caller_body, child_frame))
    print(
        f"{CASE}: child_frame={child_frame} caller_frame_loads={len(faults)} "
        f"callee_frame_loads={len(frame_loads)}"
    )
    if faults:
        sys.exit("the caller reloads the child frame instead of calling with the hidden quadruple: " + "; ".join(faults[:3]))
    return 0


if __name__ == "__main__":
    sys.exit(main())
