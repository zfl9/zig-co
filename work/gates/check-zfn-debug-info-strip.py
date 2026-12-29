#!/usr/bin/env python3
"""Check that a stripped module carries no zfn debug record.

The negative half of `check-zfn-debug-info.py`. That gate pins the records a Debug module must have
and runs the three modes that keep them; this one runs the two modes that remove them. They are
separate gates because the two halves answer different questions and each pays for its own compiles:
the positive half needs all three modes that keep records, the negative half two that drop them, and
one process running five modes in a row is five suites' worth of startup on one pool slot.

`-fstrip` drops the records while the module keeps Debug's safety, and `-OReleaseSmall` implies it.
Both reach the lowering with `dbg_stmt` gone, so a record emitted from a stale location shows up
here as a leftover intrinsic, and nowhere else: the program still runs and prints the right bytes.

The body check is deliberately per-zfn: a module may still hold debug info for an unrelated ordinary
function, and the strip modes disable only the zfn's own records.

Usage:
    python3 work/gates/check-zfn-debug-info-strip.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/tmp/scratch/gate-zfn-debug-info-strip"
CASES = (
    "basic-params-yield",
    "catch-minimal",
    "zfn-debug-shadow",
    "zfn-debug-vars",
)
# The zfn body each case's record would live in, with the module as the positive gate reads it.
# `basic-params-yield.counter` is the one case whose discarded parameter proves absence of a
# record, not presence of one.
SYMBOL = {
    "basic-params-yield": "basic-params-yield.counter",
    "catch-minimal": "catch-minimal.leaf",
    "zfn-debug-shadow": "zfn-debug-shadow.shadowed",
    "zfn-debug-vars": "zfn-debug-vars.worker",
}
NEGATIVE_MODES = (
    ("fstrip", "-fstrip"),
    ("releasesmall", "-OReleaseSmall"),
)
DEBUG_RECORD = re.compile(r"\bllvm\.dbg\.[A-Za-z_.]+|#dbg_[a-z_]+")


def function_body(ir: str, symbol: str) -> str:
    define = re.compile(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", re.M)
    match = define.search(ir)
    if match is None:
        sys.exit(f"missing the {symbol} definition: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def main() -> int:
    for mode, flag in NEGATIVE_MODES:
        pins = run_pins(CASES, f"{RUN_ROOT}/{mode}", extra_flags=flag, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        for case in CASES:
            path = pins.run_dir / f"t_{case}.pre.ll"
            if not path.is_file():
                sys.exit(f"missing {path}: the engine kept no module for {case} ({mode})")
            symbol = SYMBOL[case]
            found = DEBUG_RECORD.findall(function_body(path.read_text(errors="replace"), symbol))
            if found:
                sys.exit(f"{case} ({mode}): {symbol} still has debug records: {found[:3]}")
        print(f"{mode}: no zfn debug record or intrinsic")
    return 0


if __name__ == "__main__":
    sys.exit(main())
