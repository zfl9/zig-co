#!/usr/bin/env python3
"""Check the lowered zfn's user parameters, locals and hidden locals in the pre-optimization IR.

The hidden ABI triple (task/frame/result) is plumbing: it must stay a named local, never a formal
parameter. User parameters are frame slots, not machine arguments, so the lowering adds a
`dbg_param_ptr` record for each one that has an emitted reader; `airArg` cannot build it because
the machine prototype has no such argument. A parameter with no reader (`_ = param;`) gets no
record at all, because this pass may not add an address instruction just to name it.

The gate reads the pre-optimization module the backend is given, because none of this is observable
in a program's behaviour. It pins:

  * the user parameters `a`/`b` and the ordinary control's `seed`/`v` are formal parameters;
  * `var`/`const` names are non-formal locals and use `dbg.declare` when their home is storage;
  * `task`/`frame`/`result` are named locals, not formal parameters;
  * a no-reader parameter (`basic-params-yield.counter`'s `limit`) is absent;
  * Debug/ReleaseSafe/ReleaseFast all carry the records (the only switch is `mod.strip`);
  * `-fstrip` and default ReleaseSmall carry no debug intrinsic or record at all.

Usage:
    python3 work/gates/check-zfn-debug-info.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/tmp/scratch/gate-zfn-debug-info"
CASES = (
    "basic-params-yield",
    "catch-min",
    "zfn-debug-vars",
)
# A positive mode is a non-strip build; the record homes differ between Debug and the optimized
# modes only for ordinary `airArg` parameters, which the control assertions cover.
POSITIVE_MODES = (
    ("debug", ""),
    ("releasesafe", "-OReleaseSafe"),
    ("releasefast", "-OReleaseFast"),
)
NEGATIVE_MODES = (
    ("fstrip", "-fstrip"),
    ("releasesmall", "-OReleaseSmall"),
)
DEBUG_RECORD = re.compile(r"\bllvm\.dbg\.[A-Za-z_.]+|#dbg_[a-z_]+")
DBG_CALL = re.compile(r"@llvm\.dbg\.(declare|value)\(metadata [^,]+, metadata !(\d+)")
VAR = re.compile(r'^!(\d+) = !DILocalVariable\(name: "([^"]*)"(?:, arg: (\d+))?', re.M)


def function_body(ir: str, symbol: str) -> str:
    define = re.compile(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", re.M)
    match = define.search(ir)
    if match is None:
        sys.exit(f"missing the {symbol} definition: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def variable_table(ir: str) -> dict[str, tuple[str, int | None]]:
    """Map a metadata id to (source name, DWARF arg number or None)."""
    table: dict[str, tuple[str, int | None]] = {}
    for match in VAR.finditer(ir):
        arg = int(match.group(3)) if match.group(3) is not None else None
        table[match.group(1)] = (match.group(2), arg)
    return table


def debug_calls(body: str) -> list[tuple[str, str]]:
    """The (kind, metadata id) pairs a function body's debug calls name."""
    return DBG_CALL.findall(body)


def body_variables(ir: str, body: str) -> dict[str, tuple[str, int | None]]:
    """The variables a function body actually references, keyed by source name."""
    table = variable_table(ir)
    return {
        table[vid][0]: table[vid]
        for _, vid in debug_calls(body)
        if vid in table
    }


def check_positive(ir: str, case: str, mode: str) -> None:
    if case == "zfn-debug-vars":
        worker = function_body(ir, "zfn-debug-vars.worker")
        ordinary = function_body(ir, "zfn-debug-vars.ordinary")
        worker_vars = body_variables(ir, worker)
        for name, arg in (("a", 1), ("b", 2)):
            if worker_vars.get(name) != (name, arg):
                sys.exit(f"{case} ({mode}): {name} is not formal parameter {arg}: {worker_vars.get(name)}")
        for name in ("total", "fixed", "task", "frame", "result"):
            if worker_vars.get(name, (name, None))[1] is not None:
                sys.exit(f"{case} ({mode}): {name} became a formal parameter")
        table = variable_table(ir)
        declared = {table[vid][0] for kind, vid in debug_calls(worker) if kind == "declare" and vid in table}
        values = {table[vid][0] for kind, vid in debug_calls(worker) if kind == "value" and vid in table}
        for name in ("a", "b"):
            if name not in values:
                sys.exit(f"{case} ({mode}): {name} is not a formal-parameter dbg.value; values={sorted(values)}")
        for name in ("total", "fixed"):
            if name not in declared:
                sys.exit(f"{case} ({mode}): {name} has no dbg.declare home; declared={sorted(declared)}")
        for name in ("task", "frame", "result"):
            if name not in values:
                sys.exit(f"{case} ({mode}): {name} is not a dbg.value local; values={sorted(values)}")
        ordinary_vars = body_variables(ir, ordinary)
        if ordinary_vars.get("seed", ("", None))[1] != 1:
            sys.exit(f"{case} ({mode}): the ordinary control lost its formal parameter")
        return

    if case == "catch-min":
        leaf = function_body(ir, "catch-min.leaf")
        control = function_body(ir, "catch-min.fallible")
        leaf_vars = body_variables(ir, leaf)
        control_vars = body_variables(ir, control)
        if leaf_vars.get("v", ("", None))[1] != 1:
            sys.exit(f"{case} ({mode}): the user parameter v is not formal parameter 1")
        for name in ("task", "frame", "result"):
            if leaf_vars.get(name, ("", None))[1] is not None:
                sys.exit(f"{case} ({mode}): hidden local {name} became a formal parameter")
        if "task" not in leaf_vars or "frame" not in leaf_vars:
            sys.exit(f"{case} ({mode}): the hidden locals are missing from the leaf: {sorted(leaf_vars)}")
        if control_vars.get("v", ("", None))[1] is None:
            sys.exit(f"{case} ({mode}): the ordinary control lost its parameter record")
        return

    if case == "basic-params-yield":
        body = function_body(ir, "basic-params-yield.counter")
        body_vars = body_variables(ir, body)
        if "limit" in body_vars:
            sys.exit(f"{case} ({mode}): a no-reader parameter gained a debug variable")
        if "task" not in body_vars or "frame" not in body_vars:
            sys.exit(f"{case} ({mode}): the hidden locals are missing: {sorted(body_vars)}")
        return

    sys.exit(f"unpinned case {case}")


def check_negative(ir: str, case: str, mode: str) -> None:
    # The body check is deliberately per-zfn: a module may still hold debug info for an unrelated
    # ordinary function, and the negative modes disable only the zfn's own records.
    symbol = {
        "zfn-debug-vars": "zfn-debug-vars.worker",
        "catch-min": "catch-min.leaf",
        "basic-params-yield": "basic-params-yield.counter",
    }[case]
    body = function_body(ir, symbol)
    found = DEBUG_RECORD.findall(body)
    if found:
        sys.exit(f"{case} ({mode}): {symbol} still has debug records: {found[:3]}")


def main() -> int:
    for mode, flag in POSITIVE_MODES:
        pins = run_pins(CASES, f"{RUN_ROOT}/{mode}", extra_flags=flag, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        for case in CASES:
            path = pins.run_dir / f"t_{case}.pre.ll"
            if not path.is_file():
                sys.exit(f"missing {path}: the engine kept no module for {case} ({mode})")
            check_positive(path.read_text(errors="replace"), case, mode)
        print(f"{mode}: user parameters/local records/hidden locals present")

    for mode, flag in NEGATIVE_MODES:
        pins = run_pins(CASES, f"{RUN_ROOT}/{mode}", extra_flags=flag, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        for case in CASES:
            path = pins.run_dir / f"t_{case}.pre.ll"
            if not path.is_file():
                sys.exit(f"missing {path}: the engine kept no module for {case} ({mode})")
            check_negative(path.read_text(errors="replace"), case, mode)
        print(f"{mode}: no zfn debug record or intrinsic")
    return 0


if __name__ == "__main__":
    sys.exit(main())
