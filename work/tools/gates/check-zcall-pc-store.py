#!/usr/bin/env python3
"""Check that a zcall site records the caller's resume ordinal only on its yielded edge.

`emitChildCall` compares the callee's `DriveStatus` with `.yielded` and branches. The caller's `pc`
store is live only when that comparison is true: a callee that finished in this drive leaves the
caller's `pc` unread, because the next drive either resumes at a later suspension point (which
writes its own ordinal) or returns through the shared done exit. The store therefore belongs in the
block the yielded edge targets, not before the comparison. Only the pre-optimization IR shows the
difference; the frame is caller-owned memory, so LLVM cannot sink or remove the done-path store.

The case (`tests/zcall-pc-store.zig`) has a pure-return tail site whose guard is elided and a
non-tail site whose guard is kept. Both must place the caller `pc` store in the yielded-edge block,
which pins the edge placement independently of the guard decision. The callee's own `pc = 0` setup
store and a `@yield`'s store are different writes and stay where they are.

Blind spots, by construction:
  * it reads one case, so a site shape only another program reaches is not covered;
  * it reads the pre-optimization IR by symbol name, so renaming the case or its functions fails
    the lookups instead of passing silently;
  * it follows the caller frame's field-0 GEP directly; a store that laundered the pointer through
    memory or a `select` would pass. The lowering builds neither.

Usage:
    python3 work/tools/gates/check-zcall-pc-store.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zcall-pc-store"
RUN_ROOT = "work/log/gate-zcall-pc-store"
IR_PATH = LOG_ROOT / "gate-zcall-pc-store" / "ir.ll"

VALUE = r"%[-A-Za-z$._0-9]+"
STORE = re.compile(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")\b")
FIELD0 = re.compile(r"^\s*(" + VALUE + r") = getelementptr\b[^\n]*\bptr (" + VALUE + r"), i32 0, i32 0\b")
LABEL = re.compile(r"^([A-Za-z$._][-A-Za-z$._0-9]*):$")
BR_COND = re.compile(r"^\s*br i1 [^,]+, label %([^\s,]+), label %([^\s,]+)")
BR = re.compile(r"^\s*br label %([^\s,]+)")
CALL = re.compile(r"^\s*(" + VALUE + r") = call\b")


def paren_end(text: str, open_pos: int) -> int:
    """The index of the `)` that closes the `(` at `open_pos`, attributes included."""
    depth = 0
    for pos in range(open_pos, len(text)):
        if text[pos] == "(":
            depth += 1
        elif text[pos] == ")":
            depth -= 1
            if depth == 0:
                return pos
    sys.exit("an unterminated parameter list in the IR: the file is truncated")


def function_body(ir: str, symbol: str) -> str:
    """The text between a function's define line and its closing brace."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        sys.exit(f"missing the {symbol} definition in {IR_PATH}: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def define_params(ir: str, symbol: str) -> list[str]:
    """The `%value` of each parameter on the function's define line."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\(", ir, re.M)
    if match is None:
        sys.exit(f"missing the {symbol} parameter list in {IR_PATH}")
    open_pos = match.end() - 1
    end = paren_end(ir, open_pos)
    return re.findall(VALUE, ir[open_pos + 1:end])


def split_blocks(body: str) -> tuple[list[str], list[dict[str, object]], list[str]]:
    """Split a function body into labelled blocks, keeping a line-to-block map."""
    lines = body.splitlines()
    block_of: list[str] = [""] * len(lines)
    blocks: list[dict[str, object]] = []
    current: dict[str, object] | None = None
    for index, line in enumerate(lines):
        match = LABEL.match(line)
        if match is not None:
            current = {"label": match.group(1), "lines": []}
            blocks.append(current)
        if current is not None:
            block_of[index] = str(current["label"])
            cast_lines = current["lines"]
            assert isinstance(cast_lines, list)
            cast_lines.append(line)
    return lines, blocks, block_of


def predecessors(blocks: list[dict[str, object]]) -> dict[str, set[str]]:
    """Map each branch target to the blocks that name it."""
    preds: dict[str, set[str]] = {}
    for block in blocks:
        label = str(block["label"])
        lines = block["lines"]
        assert isinstance(lines, list)
        for line in lines:
            match = BR_COND.match(line)
            if match is not None:
                preds.setdefault(match.group(1), set()).add(label)
                preds.setdefault(match.group(2), set()).add(label)
                break
            match = BR.match(line)
            if match is not None:
                preds.setdefault(match.group(1), set()).add(label)
                break
    return preds


def check_function(ir: str, name: str) -> list[str]:
    """Check one caller's pc store placement; return the failure lines."""
    symbol = f"{CASE}.{name}"
    params = define_params(ir, symbol)
    if len(params) not in (3, 4):
        sys.exit(
            f"{symbol} takes {len(params)} parameters, expected the hidden triple "
            "(plus an optional trace pointer)"
        )
    frame = params[-2]
    body = function_body(ir, symbol)
    lines, blocks, block_of = split_blocks(body)
    faults: list[str] = []

    pc_ptr = None
    for line in lines:
        match = FIELD0.match(line)
        if match is not None and match.group(2) == frame:
            pc_ptr = match.group(1)
            break
    if pc_ptr is None:
        sys.exit(f"{symbol} has no frame field-0 pointer: the caller frame shape changed")

    stores = [
        (index, block_of[index])
        for index, line in enumerate(lines)
        if (match := STORE.match(line)) is not None and match.group(1) == pc_ptr
    ]
    if len(stores) != 1:
        faults.append(f"{symbol}: {len(stores)} stores through caller pc {pc_ptr}, want 1")
        return faults

    call_index = None
    call_value = None
    for index, line in enumerate(lines):
        if f"@{CASE}.callee(" in line and " = call " in line:
            match = CALL.match(line)
            if match is not None:
                call_index = index
                call_value = match.group(1)
                break
    if call_index is None or call_value is None:
        sys.exit(f"{symbol} has no call to {CASE}.callee: the case shape changed")

    cmp_value = None
    branch_index = None
    for index in range(call_index + 1, len(lines)):
        line = lines[index]
        if cmp_value is None and f"icmp eq i1 {call_value}, false" in line:
            match = re.match(r"^\s*(" + VALUE + r") = icmp ", line)
            if match is None:
                sys.exit(f"{symbol} holds an unparsable comparison: {line.strip()}")
            cmp_value = match.group(1)
            continue
        if cmp_value is not None and f"br i1 {cmp_value}," in line:
            branch_index = index
            break
    if cmp_value is None or branch_index is None:
        sys.exit(f"{symbol} has no yielded/done branch after its call: {IR_PATH}")

    match = BR_COND.match(lines[branch_index])
    if match is None:
        sys.exit(f"{symbol} has an unparsable yielded/done branch: {lines[branch_index].strip()}")
    yielded_target, done_target = match.group(1), match.group(2)

    call_block = block_of[call_index]
    store_index, store_block = stores[0]
    preds = predecessors(blocks)
    if store_block != yielded_target:
        faults.append(
            f"{symbol}: pc store sits in {store_block or '<no label>'}, want the yielded target {yielded_target}"
        )
    if preds.get(store_block) != {call_block}:
        faults.append(
            f"{symbol}: yielded-edge block {store_block} has predecessors {sorted(preds.get(store_block, set()))}, "
            f"want only the call block {call_block}"
        )
    if store_block in (call_block, done_target):
        faults.append(f"{symbol}: pc store is reachable from the done edge ({store_block} == {done_target})")
    if store_index < branch_index:
        faults.append(f"{symbol}: pc store sits before the yielded/done branch")
    print(
        f"{name}: pc={pc_ptr} call_block={call_block} yielded={yielded_target} "
        f"done={done_target} store_block={store_block}"
    )
    return faults


def main() -> int:
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((CASE,), RUN_ROOT, extra_flags=f"--verbose-llvm-ir={IR_PATH}")
    pins.require_pass()
    if not IR_PATH.is_file():
        sys.exit(f"the IR was not written to {IR_PATH}: is --verbose-llvm-ir still honored?")
    ir = IR_PATH.read_text(errors="replace")
    faults: list[str] = []
    for name in ("tail", "used"):
        faults.extend(check_function(ir, name))
    if faults:
        sys.exit("zcall pc store is not on the yielded edge: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
