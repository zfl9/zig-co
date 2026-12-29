#!/usr/bin/env python3
"""Check inline-candidate zcall sites inline their callee and denied shapes keep the call.

Reads pre-optimization IR call edges of the inline pin cases and compares them with the expected
per-function callee counts. Value and cancellation assertions stay in the pin cases.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zcall-inline"
IR_ROOT = LOG_ROOT / "gate-zcall-inline"

# case -> function -> {callee suffix: expected call count}. A missing callee key means "no call to
# any function of this case". The call count is per direct call instruction in the function's
# pre-optimization body.
EXPECT = {
    "zfn-inline": {
        "leaf_wrapper": {},
        "coerced_site": {"leaf": 1},
        "add_zero": {"leaf": 1},
        "field_site": {"big_leaf": 1},
        "noinline_wrapper": {"noinline_leaf": 1},
        "method_wrapper": {},
        "top": {},
        "exited_defer": {},
        "alias_tail": {},
        "arm_tail": {},
        "alias_tail_observed": {"leaf": 1},
        "alias_arm": {"leaf": 1},
        "alias_defer_tail": {"leaf": 1},
        "alias_errdefer_tail": {"leaf": 1},
        "live_defer": {"leaf": 1},
        "eu_wrapper": {},
        "try_site": {"eu_leaf": 1},
        "catch_site": {"eu_leaf": 1},
        "orelse_site": {"opt_leaf": 1},
        "generic_wrapper": {},
        "big_wrapper": {},
        "void_wrapper": {},
        "live_errdefer": {"eu_leaf": 1},
        "widening_wrapper": {"widening_leaf": 1},
        "ies_wrapper": {"ies_leaf": 1},
        "ies_caller": {"eu_leaf": 1},
    },
    "zfn-inline-cancel": {
        "cancel_root": {},
        "comp_root": {"comp_leaf": 2},
        "errdefer_root": {"cancel_errdefer": 1},
        "cancel_errdefer": {"cancel_eu_leaf": 1},
        "alias_store_root": {"cancel_leaf": 1},
        "defer_tail_root": {"cancel_leaf": 1},
    },
}


def function_body(ir: str, symbol: str) -> str | None:
    """The text between a function's define line and its closing brace."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def direct_calls(body: str, case: str) -> list[str]:
    """Every direct call target in `body` that belongs to the case's own namespace."""
    prefix = case + "."
    calls: list[str] = []
    for match in re.finditer(r"\bcall\b[^\n]*?@([A-Za-z0-9_.$.-]+)\(", body):
        target = match.group(1)
        if target.startswith(prefix):
            calls.append(target[len(prefix):])
    return calls


def main() -> int:
    IR_ROOT.mkdir(parents=True, exist_ok=True)
    for case, functions in EXPECT.items():
        ir_path = IR_ROOT / f"{case}.ll"
        pins = run_pins((case,), RUN_ROOT, extra_flags=f"--verbose-llvm-ir={ir_path}", exact=True)
        pins.require_pass()
        ir = ir_path.read_text(errors="replace")
        for function, expected in functions.items():
            body = function_body(ir, f"{case}.{function}")
            if body is None:
                sys.exit(f"missing the {case}.{function} definition in {ir_path}: the case shape changed")
            actual = direct_calls(body, case)
            for callee in actual:
                if callee not in expected:
                    sys.exit(
                        f"{case}.{function} still calls {case}.{callee}: the site was not inlined "
                        f"(or the shape should have denied the inline)"
                    )
            for callee, want in expected.items():
                got = actual.count(callee)
                if got != want:
                    sys.exit(f"{case}.{function} calls {case}.{callee} {got} time(s), want {want}")
            print(f"{case}.{function}: " + (", ".join(f"{k} x{v}" for k, v in expected.items()) or "no case calls"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
