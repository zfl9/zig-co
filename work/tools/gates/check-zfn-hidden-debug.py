#!/usr/bin/env python3
"""Check that a lowered zfn gives its hidden triple no debug home.

`airArg` materializes every parameter for the debugger: a Debug build an `alloca` plus the store that
fills it, wrapped in `llvm.dbg.declare`; the other modes hand the value to `llvm.dbg.value` instead. A
lowered zfn's hidden triple (task/frame/result) is ABI plumbing that AstGen appends with an empty
name, so the variable those intrinsics describe cannot be shown by name -- while its Debug home sits
in the entry block, which every drive re-executes (a resume re-enters through the pc dispatch, which
the entry block dominates). The backend therefore skips the debug materialization for exactly those
parameters and for nothing else.

None of that shows up in a program's behaviour, so the pre-optimization IR is the only evidence.
This gate requires, per pinned case:

  * the lowered zfn body holds no debug intrinsic and no debug record at all;
  * an ordinary function in the same module that takes a named runtime parameter still has one, in Debug
    and in ReleaseSafe -- the control that says the skip is targeted rather than a global
    debug-info regression.

Blind spots, by construction:
  * it matches both the intrinsic spelling (`llvm.dbg.*`) and the record spelling (`#dbg_*`), because
    a later switch to LLVM debug records would otherwise make "no intrinsics" pass vacuously;
  * it pins named symbols (`<case>.<fn>`), so a case rename fails the lookup instead of passing
    silently;
  * it reads only the two modes whose parameter debug path differs (Debug: `alloca` + `declare`,
    ReleaseSafe: `value`); ReleaseFast drops parameter debug info up front (`mod.strip`), so it has
    nothing to assert here.

Usage:
    python3 work/tools/gates/check-zfn-hidden-debug.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zfn-hidden-debug"
# The lowered zfn to pin, and the ordinary named-parameter function that is its control. `catch-min`
# carries both; `basic-params-yield.counter` is the corpus row the hidden-triple shape was recorded
# on, and it has no ordinary named-parameter twin.
CASES = (
    ("basic-params-yield", "basic-params-yield.counter", None),
    ("catch-min", "catch-min.leaf", "catch-min.fallible"),
)
# Debug lays a parameter down as an alloca + declare; ReleaseSafe passes it to dbg.value. The
# control's parameter is the only debug subject in its body, so the expected record is exact.
MODES = (("debug", "", "llvm.dbg.declare"), ("releasesafe", "-OReleaseSafe", "llvm.dbg.value"))
DEBUG_RECORD = re.compile(r"\bllvm\.dbg\.[A-Za-z_.]+|#dbg_[a-z_]+")


def function_body(ir: str, symbol: str) -> str | None:
    define = re.compile(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", re.M)
    match = define.search(ir)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def main() -> int:
    # One engine run per mode: the two pins of a mode share the -O level but not a module, and
    # ZIG_CO_IR names the emitted module after the unit, so one invocation keeps both modules and the
    # two compiles overlap (see check-zfn-param-load.py for why one invocation per case is not used).
    for mode, flag, control_record in MODES:
        pins = run_pins(
            tuple(case for case, _, _ in CASES),
            f"{RUN_ROOT}/{mode}",
            extra_flags=flag,
            extra_env={"ZIG_CO_IR": "pre"},
        )
        pins.require_pass()
        for case, zfn, control in CASES:
            ir_path = pins.run_dir / f"t_{case}.pre.ll"
            if not ir_path.is_file():
                sys.exit(f"missing {ir_path}: the engine kept no module for {case} ({mode})")
            ir = ir_path.read_text(errors="replace")
            body = function_body(ir, zfn)
            if body is None:
                sys.exit(f"missing the {zfn} definition in {ir_path}: the case shape changed")
            records = DEBUG_RECORD.findall(body)
            if records:
                sys.exit(f"{zfn} ({mode}) still materializes debug info for its hidden parameters: " + "; ".join(records[:3]))
            if control is None:
                print(f"{case} ({mode}): {zfn} has no debug intrinsic")
                continue
            control_body = function_body(ir, control)
            if control_body is None:
                sys.exit(f"missing the control {control} in {ir_path}: the case shape changed")
            control_records = DEBUG_RECORD.findall(control_body)
            if control_records != [control_record]:
                sys.exit(
                    f"{control} ({mode}) no longer states its parameter as one {control_record}: "
                    f"found {control_records or 'nothing'}; the skip is not targeted"
                )
            print(f"{case} ({mode}): {zfn} has no debug intrinsic, {control} keeps {control_record}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
