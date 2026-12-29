#!/usr/bin/env python3
"""Check that lowered zfns dispatch through a dense switch without block addresses.

An indirect branch or block address in a lowered zfn body prevents LLVM from inlining it. The gate
reads the pre-optimization IR of one zcall chain and requires no `indirectbr` or `blockaddress` in
a non-fuzz lowered zfn, and a switch dispatch even when the body has only one continuation.
Coverage-point addresses under `-ffuzz` belong to `check-zfn-coverage.py`.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASES = ("zcall-chain-result",)
RUN_ROOT = "work/log/gate-dispatch-shape"
# The IR belongs to the evidence of a run, so it lives in this gate's private root under work/log, at a
# fixed name: the engine takes the path as a compiler flag before the run directory exists, and a
# stamped name there would leave one 13MB file per run behind with nothing that prunes it.
IR_PATH = LOG_ROOT / "gate-dispatch-shape" / "ir.ll"
ZFN = re.compile(r"^define [^\n]*@(%s\.[A-Za-z_0-9]+)\(" % re.escape(CASES[0]), re.M)


def zfn_bodies(ir: str) -> dict[str, str]:
    bodies: dict[str, str] = {}
    for match in ZFN.finditer(ir):
        end = ir.find("\n}\n", match.end())
        if end < 0:
            sys.exit(f"function {match.group(1)} never closes: the IR is truncated")
        bodies[match.group(1)] = ir[match.end() : end]
    return bodies


def main() -> int:
    # The IR is written by a flag the engine passes through (without `-ffuzz`: this gate pins the
    # unconditional dispatch shape), so the run has to succeed before the file exists at all.
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins(CASES, RUN_ROOT, extra_flags=f"--verbose-llvm-ir={IR_PATH}")
    pins.require_pass()
    path = IR_PATH
    if not path.is_file():
        sys.exit(f"the IR was not written to {IR_PATH}: is --verbose-llvm-ir still honored?")
    bodies = zfn_bodies(path.read_text(errors="replace"))
    if len(bodies) < 2:
        sys.exit(f"found {len(bodies)} zfns in {IR_PATH}: the case shape changed, fix the gate")

    # Only functions that dispatch are lowered zfns: the module also holds the program's ordinary entry point
    # under the same name prefix, and it has no pc to read. Every zfn does have one, because a zfn
    # body must contain a zcall or a yield and every site is a dispatch case, so a lowered zfn that lost
    # its switch would simply drop out of this set -- which is what the count below watches for.
    dispatching_zfns = {name: body for name, body in bodies.items() if "switch " in body}
    skipped = sorted(name.split(".")[-1] for name in bodies if name not in dispatching_zfns)
    if len(dispatching_zfns) < 3:
        sys.exit(f"only {len(dispatching_zfns)} dispatching zfns in {IR_PATH} (skipped: {skipped}): the case shape changed")

    faults: list[str] = []
    for name, body in sorted(dispatching_zfns.items()):
        short = name.split(".")[-1]
        indirect = body.count("indirectbr")
        addresses = body.count("blockaddress")
        switches = body.count("switch ")
        print(f"{short}: switch={switches} indirectbr={indirect} blockaddress={addresses}")
        if indirect:
            faults.append(f"{short}: {indirect} indirect branch(es) in the lowered zfn body")
        if addresses:
            faults.append(f"{short}: {addresses} block address(es) in the lowered zfn body")
    print(f"ordinary functions skipped: {skipped}")
    if faults:
        sys.exit("dispatch shape broken, lowered zfns can no longer be inlined: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
