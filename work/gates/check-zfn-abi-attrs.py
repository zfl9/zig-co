#!/usr/bin/env python3
"""Check that a lowered zfn states the true alignment and extent of its hidden parameters.

A lowered zfn takes exactly the hidden quadruple `(task, frame, result, params)`. The first three are
erased to `*anyopaque`/`?*anyopaque` so that one prototype serves every zfn and the task head can
name its own entry; the fourth is `?*const anyopaque` for the optional stack tuple. The erasure
costs the alignment: `addByValParamAttrs` can only claim `align 1` for `anyopaque`.
That claim is true, so nothing breaks, but it is weaker than what the pass proved, and the transforms
that must *derive* an alignment without a typed access of their own (widened vector accesses,
memcpy-style moves, object-size queries) lose the fact. The backend therefore restates each region's
own alignment and extent from the types the pass registered (the head, the frame, and the user result).
Nothing else can see this: the program still runs and every frame still reports the same bytes.

This gate reads the pre-optimization IR of the `zcall-chain-result` case and requires, for every
lowered zfn (a function whose parameter list is the hidden quadruple, plus the optional trace pointer):
  * every hidden parameter carries an `align`;
  * the head's alignment is greater than the erased `1` (the fact is restated, not copied from
    `*anyopaque`), its extent exists, is a multiple of the alignment, and the `(align, extent)` pair
    is identically the same across the case's zfns -- one head type governs one compilation, so a
    per-zfn value would mean the number came from the caller;
  * the frame's extent exists and is a multiple of its alignment (a one-byte frame legitimately keeps
    `align 1`, so the extent is the frame's signal);
  * the result parameter carries an extent unless the zfn returns no runtime bits, where the extent
    must be absent (the caller passes a null pointer there);
  * the fourth hidden parameter (`params`) is a caller stack tuple pointer, not one of the three
    task-memory regions, so it carries no restated `dereferenceable` extent.

Blind spots, by construction:
  * it watches one case, so a hidden-parameter shape only another program reaches is not covered;
  * it reads the pre-optimization IR by symbol prefix, so renaming the case fails the lookups instead
    of passing silently; the void-returning control is named here for the same reason;
  * it checks the attributes, not the addresses: whether the frame really is that aligned is the
    layout invariant's business (`docs/z-spec.md`), which `checkSlotAlign` and the frame-alignment
    cases pin on the AIR side.

Usage:
    python3 work/gates/check-zfn-abi-attrs.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zcall-chain-result"
RUN_ROOT = "work/log/gate-zfn-abi-attrs"
# The IR is evidence of this run, so it lands in the gate's private root under work/log at a fixed
# name: the engine takes the path as a compiler flag before the run directory exists.
IR_PATH = LOG_ROOT / "gate-zfn-abi-attrs" / "ir.ll"
# The case's no-result control: a `void`-returning zfn receives a null result pointer, so claiming an
# extent for it would be a false promise.
VOID_ZFN = "yield_leaf"
# A lowered zfn carries the hidden quadruple, and error tracing prepends one trace pointer to an
# `auto`-cc signature, so a definition measured here is one whose parameter list is four or five
# erased pointers. Ordinary functions of the same module have other shapes (the case's `main` takes the
# trace pointer alone).
DEFINE = re.compile(r"^define [^\n]*@([A-Za-z_0-9.$-]+)\(([^\n]*)\)[^\n]*\{$", re.M)
ALIGN = re.compile(r"\balign (\d+)\b")
DEREF = re.compile(r"\bdereferenceable\((\d+)\)")
TASK_POS = -4
FRAME_POS = -3
RESULT_POS = -2
PARAMS_POS = -1


def lowered_zfns(ir: str) -> dict[str, list[str]]:
    """The parameter text of every lowered zfn in the module, keyed by its symbol's last component."""
    found: dict[str, list[str]] = {}
    for match in DEFINE.finditer(ir):
        symbol, params = match.group(1), match.group(2)
        if not symbol.startswith(CASE + "."):
            continue
        parts = [part.strip() for part in params.split(", ") if part.strip()]
        if len(parts) not in (4, 5) or not all(part.startswith("ptr") for part in parts):
            continue
        found[symbol.split(".", 1)[1]] = parts
    return found


def main() -> int:
    # The IR is written by a flag the engine passes through, so the run has to succeed before the
    # file exists at all; the case's own assertion is what proves the attributes did not change
    # behavior.
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((CASE,), RUN_ROOT, extra_flags=f"--verbose-llvm-ir={IR_PATH}")
    pins.require_pass()
    zfns = lowered_zfns(IR_PATH.read_text(errors="replace"))
    if len(zfns) < 3:
        sys.exit(f"found {len(zfns)} lowered zfns in {IR_PATH}: the case shape changed")
    if VOID_ZFN not in zfns:
        sys.exit(f"the no-result control {CASE}.{VOID_ZFN} is missing: the case shape changed")

    faults: list[str] = []
    heads: dict[str, tuple[int, int]] = {}
    saw_occupying_result = False
    for name, params in sorted(zfns.items()):
        readings: list[str] = []
        for role, param in (
            ("task", params[len(params) + TASK_POS]),
            ("frame", params[len(params) + FRAME_POS]),
            ("result", params[len(params) + RESULT_POS]),
        ):
            align = ALIGN.search(param)
            deref = DEREF.search(param)
            if align is None:
                faults.append(f"{name}: the {role} parameter states no alignment")
                readings.append(f"{role}=align-none")
                continue
            align_value = int(align.group(1))
            readings.append(f"{role}=align {align_value}")
            # `align 1` is the erased value: the head is a struct with a pointer field, so a `1` here
            # means the fact was copied from `*anyopaque` instead of restated from the type.
            if role == "task" and align_value <= 1:
                faults.append(f"{name}: the head parameter still carries the erased align 1")
            # The result parameter has no extent to claim when the zfn returns no runtime bits.
            if role == "result" and name == VOID_ZFN:
                if deref is not None:
                    faults.append(f"{name}: claims an extent for a result its caller never passes")
                continue
            if deref is None:
                faults.append(f"{name}: the {role} parameter states no extent")
                continue
            extent = int(deref.group(1))
            readings[-1] += f" dereferenceable {extent}"
            if extent == 0 or extent % align_value != 0:
                faults.append(
                    f"{name}: the {role} parameter's extent {extent} is not a multiple of align {align_value}"
                )
            if role == "task":
                heads[name] = (align_value, extent)
            if role == "result":
                saw_occupying_result = True
        params_param = params[len(params) + PARAMS_POS]
        if DEREF.search(params_param) is not None:
            faults.append(f"{name}: the params parameter claims a region extent: {params_param}")
        readings.append(f"params={'extent!' if DEREF.search(params_param) else 'no-extent'}")
        print(f"{name}: {' '.join(readings)}")

    # One head type governs one compilation, so every zfn in the case must read the same pair; a
    # per-zfn value would mean the number was taken from the caller instead of the head's type.
    distinct_heads = sorted(set(heads.values()))
    print(f"head (align, extent) pairs: {distinct_heads}")
    if len(distinct_heads) != 1:
        faults.append(f"the case's zfns disagree on the head: {distinct_heads}")
    if not saw_occupying_result:
        faults.append("no zfn in the case returns a result that occupies bytes: the extent half proves nothing")
    if faults:
        sys.exit("hidden-parameter ABI attributes broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
