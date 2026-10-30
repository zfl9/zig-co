#!/usr/bin/env python3
"""Check that a lowered zfn resumes through a switch over dense indexes, not through a computed address.

The dispatch used to compute a resume address at run time: a label address plus a pc holding a byte
offset, fed to an indirect branch whose label list enumerated every continuation. It worked, and it
carried no jump table of its own, but it put two constructs into every lowered zfn -- an indirect branch, and
a block address inside each pc store. LLVM's inliner refuses a callee containing either: asked for its
missed inlining remarks it answers "uninlinable pattern (indirect branch)" and "blockaddress used
outside of callbr", both as hard never-inline decisions rather than cost. So a zcall tower could never
collapse, while the same lowered zfn inlined into the same parent in the same module as soon as both
constructs were rewritten away, measured with -pass-remarks on real pass IR.

None of that is visible to the other checks. The program still runs, the frames still report the same
bytes, and every delivery tier still reports its call result, because the shape only shows up in the IR.
So this gate compiles one zcall chain with the IR kept and fails when a lowered zfn body contains an
indirect branch or a block address, or when a lowered zfn resumes without a switch at all: a lowered zfn whose
body has a single continuation still needs one, since otherwise nothing reads the pc and the value a
resume stored would be dead.

Blind spots, by construction:
  * it watches one case, so a lowered zfn shape only a different program reaches is not covered;
  * lowered zfns are told apart from the case's plain functions by having a dispatch switch, so a lowered zfn
    that lost its switch entirely would be read as plain; the count of dispatching zfns is what
    turns that into a failure, at the price of a case that reaches fewer zfns needing the gate
    updated;
  * it reads the pre-optimization IR, which is what the pass emits. Whether the optimizer later turned
    a switch into compares or into a jump table in rodata is deliberately not asserted, because both
    leave the lowered zfn inlinable, and only the constructs that block inlining are the subject here;
  * it counts per body, so the two positive controls (zfns found, a switch present) are what keep a
    silently empty or skipped IR from reading as success.

Usage:
    python3 work/tools/gates/check-dispatch-shape.py
"""

import os
import re
import subprocess
import sys
from pathlib import Path

CASES = ("zcall-chain-result",)
RUN_ROOT = "work/log/gate-dispatch-shape"
IR_PATH = "work/tmp/gate-dispatch-shape.ll"
ZFN = re.compile(r"^define [^\n]*@(%s\.[A-Za-z_0-9]+)\(" % re.escape(CASES[0]), re.M)


def run_pins() -> Path:
    Path(RUN_ROOT).mkdir(parents=True, exist_ok=True)
    flags = os.environ.get("ZIG_CO_ZFLAGS", "")
    env = dict(
        os.environ,
        ZIG_CO_ZFLAGS=f"{flags} --verbose-llvm-ir={IR_PATH}".strip(),
        ZIG_CO_RUN_ROOT=RUN_ROOT,
    )
    run = subprocess.run(
    # A small slot count on purpose: these gates run a handful of pins, and the gate runner
    # already runs several gates at once. Asking for the engine default (16) here would put every
    # pin of every concurrent gate in flight and oversubscribe the box -- under that load a compile
    # can be killed and its verdict is lost, which reads as a pin failure that is not one.
        ["./work/run-tests.sh", "-j3", *CASES], env=env, capture_output=True, text=True, errors="replace"
    )
    if run.returncode != 0:
        sys.exit(f"the pin did not pass (rc={run.returncode}):\n{run.stdout[-2000:]}")
    dirs = sorted(Path(RUN_ROOT).glob("run-tests-*"))
    if not dirs:
        sys.exit(f"no run directory under {RUN_ROOT} (did the matrix run skip the pin?)")
    return dirs[-1]


def zfn_bodies(ir: str) -> dict[str, str]:
    bodies: dict[str, str] = {}
    for match in ZFN.finditer(ir):
        end = ir.find("\n}\n", match.end())
        if end < 0:
            sys.exit(f"function {match.group(1)} never closes: the IR is truncated")
        bodies[match.group(1)] = ir[match.end() : end]
    return bodies


def main() -> int:
    run_pins()
    path = Path(IR_PATH)
    if not path.is_file():
        sys.exit(f"the IR was not written to {IR_PATH}: is --verbose-llvm-ir still honored?")
    bodies = zfn_bodies(path.read_text(errors="replace"))
    if len(bodies) < 2:
        sys.exit(f"found {len(bodies)} zfns in {IR_PATH}: the case shape changed, fix the gate")

    # Only functions that dispatch are lowered zfns: the module also holds the program's plain entry point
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
    print(f"plain functions skipped: {skipped}")
    if faults:
        sys.exit("dispatch shape broken, lowered zfns can no longer be inlined: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
