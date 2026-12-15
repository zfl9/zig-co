#!/usr/bin/env python3
"""Check that a lowered zfn keeps the source branch and try coverage points under `-ffuzz`.

The ordinary backend emits a fuzz coverage point (a counter increment plus a PC-table entry) at
each `cond_br` arm block and at a `try` error body. The lowering pass flattens `cond_br` arms to
`z_cond_br` targets and decomposes `try` into stand-ins plus `z_cond_br`, so those points have to
travel through the `ZCondBr` payload to the target `z_label` entries. Only the pre-optimization IR
shows the counters and the PC table: at run time the values are identical with or without the
instrumentation. The case `tests/zfn-coverage.zig` holds an ordinary/zfn pair for each shape (`if`,
`try`, and the error switch of `catch`); this gate compiles it with `-ffuzz` and asserts:

  * every paired function has the expected number of coverage points;
  * its PC-table entries are the entry function pointer followed by distinct `blockaddress`es
    into that same function, and every target block exists in its body and carries a counter
    increment;
  * the lowered zfn has the same number of points as its ordinary counterpart.

The `-ffuzz` boundary is deliberate: a zfn with a flattened branch gets PC-table block addresses
just like an ordinary function with a branch, so LLVM refuses to inline it under `-ffuzz`; non-fuzz
builds emit no counter or block address at all. `work/gates/check-dispatch-shape.py` pins the
unconditional dispatch shape of the non-fuzz module.

Blind spots, by construction:
  * it reads one case, so a lowering path only another program reaches is not covered;
  * it compares point counts and target structure, not the line each PC symbolizes to;
  * it reads the pre-optimization IR by symbol name, so renaming the case's functions fails the
    lookups instead of passing silently.

Usage:
    python3 work/gates/check-zfn-coverage.py
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zfn-coverage"
RUN_ROOT = "work/log/gate-zfn-coverage"
IR_PATH = LOG_ROOT / "gate-zfn-coverage" / "ir.ll"

# (ordinary function, lowered function, expected points per side). The entry point is one point;
# `if` adds its two arm points, `try` adds its error-body point, and the `catch` error switch adds
# its two exit points.
PAIRS = (
    ("ordinary_if", "zif", 3),
    ("ordinary_try", "ztry", 2),
    ("ordinary_catch", "zcatch", 3),
)

PCS_LINE = re.compile(
    r"^@__sancov_gen_\.\d+ = private constant \[(\d+) x ptr\] \[(.*)$",
    re.M,
)
PCS_ENTRY = re.compile(
    r"ptr\s+(@[A-Za-z0-9_.$-]+|blockaddress\(@[^,]+,\s*%[^)]+\))"
)
BLOCKADDR = re.compile(r"blockaddress\(@([^,]+),\s*%([^)]+)\)")
DEFINE = re.compile(r"^define [^\n]*@([A-Za-z0-9_.$-]+)\(", re.M)
COUNTER_INCREMENT = re.compile(
    r"(?:load i8, ptr @__sancov_gen_\.\d+|getelementptr inbounds i8, ptr @__sancov_gen_\.\d+)"
)
LABEL_LINE = re.compile(r"^([A-Za-z$._0-9-]+):(?:\s*;.*)?$")


def normalize_symbol(raw: str) -> str:
    raw = raw.strip()
    if raw.startswith("@\""):
        return raw[2:-1]
    if raw.startswith("@"):
        return raw[1:]
    return raw


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(
        r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{(.*?)\n\}\n",
        ir,
        re.S | re.M,
    )
    if match is None:
        return None
    return match.group(1)


def pcs_tables(ir: str) -> dict[str, list[str]]:
    """Map each case function symbol to the raw PC entries of its fuzz table."""
    tables: dict[str, list[str]] = {}
    for match in PCS_LINE.finditer(ir):
        length = int(match.group(1))
        entries = PCS_ENTRY.findall(match.group(2))
        if not entries or not entries[0].startswith("@"):
            continue
        symbol = normalize_symbol(entries[0])
        # Other modules' private symbols can contain quoted punctuation; this gate reads only
        # the case's own tables, which are plain names.
        if not symbol.startswith(CASE + "."):
            continue
        if len(entries) != length:
            sys.exit(
                f"PC table for {symbol} declares {length} entries, parsed {len(entries)}"
            )
        if symbol in tables:
            sys.exit(f"function {symbol} has two PC tables")
        tables[symbol] = entries
    return tables


def block_labels(body: str) -> dict[str, str]:
    """Map each label name in a function body to the text of its basic block."""
    lines = body.splitlines()
    starts: list[tuple[int, str]] = []
    for index, line in enumerate(lines):
        match = LABEL_LINE.match(line)
        if match is not None:
            starts.append((index, match.group(1)))
    blocks: dict[str, str] = {}
    for pos, (start, name) in enumerate(starts):
        end = starts[pos + 1][0] if pos + 1 < len(starts) else len(lines)
        blocks[name] = "\n".join(lines[start:end])
    return blocks


def counter_increments(block: str) -> int:
    """Count fuzz counter reads or element addresses in a block's text."""
    return len(COUNTER_INCREMENT.findall(block))


def inspect(ir: str, symbol: str, expected: int, faults: list[str]) -> int:
    body = function_body(ir, symbol)
    if body is None:
        faults.append(f"{symbol}: function body missing from {IR_PATH}")
        return 0
    entries = pcs_tables(ir).get(symbol)
    if entries is None:
        faults.append(f"{symbol}: no PC table in {IR_PATH}")
        return 0
    if len(entries) != expected:
        faults.append(f"{symbol}: {len(entries)} coverage points, want {expected}")
    blocks = block_labels(body)
    seen: set[str] = set()
    if not entries[0].startswith("@"):
        faults.append(f"{symbol}: entry PC is not the function address: {entries[0]}")
    for entry in entries[1:]:
        match = BLOCKADDR.fullmatch(entry)
        if match is None:
            faults.append(f"{symbol}: non-entry PC is not a block address: {entry}")
            continue
        target_fn, label = match.groups()
        if normalize_symbol("@" + target_fn) != symbol:
            faults.append(f"{symbol}: PC block address names {target_fn}, not the function")
        if label in seen:
            faults.append(f"{symbol}: duplicate PC label {label}")
        seen.add(label)
        block = blocks.get(label)
        if block is None:
            faults.append(f"{symbol}: PC label {label} has no block in the function body")
            continue
        if counter_increments(block) == 0:
            faults.append(f"{symbol}: PC label {label} has no fuzz counter increment")
    if len(entries) != expected:
        return len(entries)
    print(f"{symbol}: points={len(entries)} labels={sorted(seen)}")
    return len(entries)


def main() -> int:
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins(
        (CASE,),
        RUN_ROOT,
        extra_flags=f"-ffuzz -lc --verbose-llvm-ir={IR_PATH}",
        exact=True,
    )
    pins.require_pass()
    if not IR_PATH.is_file():
        sys.exit(f"the IR was not written to {IR_PATH}: is --verbose-llvm-ir still honored?")
    ir = IR_PATH.read_text(errors="replace")
    defined = set(DEFINE.findall(ir))
    faults: list[str] = []
    for ordinary, lowered, expected in PAIRS:
        ordinary_symbol = f"{CASE}.{ordinary}"
        lowered_symbol = f"{CASE}.{lowered}"
        for symbol in (ordinary_symbol, lowered_symbol):
            if symbol not in defined:
                faults.append(f"{symbol}: missing from the pre-optimization IR")
        ordinary_points = inspect(ir, ordinary_symbol, expected, faults)
        lowered_points = inspect(ir, lowered_symbol, expected, faults)
        if ordinary_points != lowered_points:
            faults.append(
                f"{lowered_symbol}: lowered points {lowered_points} != ordinary {ordinary_symbol} "
                f"points {ordinary_points}"
            )
    if faults:
        sys.exit("zfn coverage mismatch: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
