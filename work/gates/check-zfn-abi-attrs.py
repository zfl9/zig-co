#!/usr/bin/env python3
"""Check that a lowered zfn states the true alignment and extent of its hidden parameters.

A lowered zfn takes the hidden quadruple `(task, frame, result, params)`. The first three are
erased to `*anyopaque`/`?*anyopaque` so that one prototype serves every zfn and the task head can
name its own entry; the fourth is `?*const anyopaque` for the tuple. The erasure
costs the alignment: `addByValParamAttrs` can only claim `align 1` for `anyopaque`. That claim is
true, so nothing breaks, but it is weaker than what the pass proved, and the transforms that must
*derive* an alignment without a typed access of their own (widened vector accesses, memcpy-style
moves, object-size queries) lose the fact. The backend therefore restates each region's own
alignment and extent from the types the pass registered (the head, the frame, and the user result),
and for `params` restates the `StackParams` tuple's alignment and `dereferenceable_or_null` extent
when the callee's tuple is non-empty (`hasStackParams`). A zero-field tuple has size 0 and align 1,
so it states the erased `align 1` and no extent.

This gate reads the pre-optimization IR of two cases:

* `zcall-chain-result`, whose zfns have no stack parameters. Every lowered zfn (a function whose
  parameter list is the hidden quadruple, plus the optional trace pointer) is checked:
  * every hidden parameter carries an `align`;
  * the head's alignment is greater than the erased `1` (the fact is restated, not copied from
    `*anyopaque`), its extent exists, is a multiple of the alignment, and the `(align, extent)` pair
    is identically the same across the case's zfns -- one head type governs one compilation, so a
    per-zfn value would mean the number came from the caller;
  * the frame's extent exists and is a multiple of its alignment (a one-byte frame legitimately keeps
    `align 1`, so the extent is the frame's signal);
  * the result parameter carries an extent unless the zfn returns no runtime bits, where the extent
    must be absent (the caller passes a null pointer there);
  * `params` is always typed null for a callee with no stack parameter, so it keeps the erased
    `align 1` and carries neither `dereferenceable` nor `dereferenceable_or_null` nor `nonnull`.
* `zstack-param-values`, which has both stack-param and non-stack-param callees. A callee with a
  non-empty `StackParams` tuple gets the tuple's real `align` and
  `dereferenceable_or_null(tuple_size)` on `params` (never `nonnull` or an absolute
  `dereferenceable`); a callee with the zero-field `.empty_tuple_type` keeps `align 1` and no
  extent. The strictest stack tuple in the case asks for align 16 while another asks for align 8,
  so a hard-coded single tuple alignment cannot pass. Every lowered zfn in the case must be listed
  as a stack-param or no-stack-param callee; an unexpected symbol fails the gate.

Blind spots, by construction:
  * it watches two cases, so a hidden-parameter shape only another program reaches is not covered;
  * it reads the pre-optimization IR by symbol prefix, so renaming a case fails the lookups instead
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

NO_STACK_CASE = "zcall-chain-result"
STACK_CASE = "zstack-param-values"
GATE_ROOT = LOG_ROOT / "gate-zfn-abi-attrs"
NO_STACK_IR = GATE_ROOT / "no-stack.ll"
STACK_IR = GATE_ROOT / "stack.ll"
# The no-result control in the no-stack case: a `void`-returning zfn receives a null result pointer,
# so claiming an extent for it would be a false promise.
VOID_ZFN = "yield_leaf"
# Expected `(align, extent)` for the `params` argument of the stack-param case's callees. The
# largest tuple's alignment (16) differs from the alignment of the tuple sizes (8/16), covering the
# "size and alignment are independent maxima" rule.
STACK_PARAMS_EXPECT = {
    "big_leaf": (8, 24),
    "vec_leaf": (16, 16),
    "root_params": (8, 16),
}
STACK_CASE_NO_PARAMS = ("empty_leaf", "caller", "frame_leaf")
# A lowered zfn carries the hidden quadruple, and error tracing prepends one trace pointer to an
# `auto`-cc signature, so a definition measured here is one whose parameter list is four or five
# erased pointers. Ordinary functions of the same module have other shapes.
DEFINE = re.compile(r"^define [^\n]*@([A-Za-z_0-9.$-]+)\(([^\n]*)\)[^\n]*\{$", re.M)
ALIGN = re.compile(r"\balign (\d+)\b")
DEREF = re.compile(r"\bdereferenceable\((\d+)\)")
DEREF_OR_NULL = re.compile(r"\bdereferenceable_or_null\((\d+)\)")
NONNULL = re.compile(r"\bnonnull\b")
READONLY = re.compile(r"\breadonly\b")
TASK_POS = -4
FRAME_POS = -3
RESULT_POS = -2
PARAMS_POS = -1


def lowered_zfns(ir: str, case: str) -> dict[str, list[str]]:
    """The parameter text of every lowered zfn in the module, keyed by its symbol's last component."""
    found: dict[str, list[str]] = {}
    for match in DEFINE.finditer(ir):
        symbol, params = match.group(1), match.group(2)
        if not symbol.startswith(case + "."):
            continue
        parts = [part.strip() for part in params.split(", ") if part.strip()]
        if len(parts) not in (4, 5) or not all(part.startswith("ptr") for part in parts):
            continue
        found[symbol.split(".", 1)[1]] = parts
    return found


def check_region_attrs(
    name: str,
    params: list[str],
    faults: list[str],
    readings: list[str],
    heads: dict[str, tuple[int, int]],
    *,
    void_zfn: str | None,
    saw_occupying_result: list[bool],
) -> None:
    """Check the task/frame/result region parameters shared by both cases."""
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
        if role == "result" and name == void_zfn:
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
            saw_occupying_result[0] = True


def check_no_stack_case(faults: list[str]) -> None:
    NO_STACK_IR.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((NO_STACK_CASE,), "work/log/gate-zfn-abi-attrs/no-stack", extra_flags=f"--verbose-llvm-ir={NO_STACK_IR}")
    pins.require_pass()
    zfns = lowered_zfns(NO_STACK_IR.read_text(errors="replace"), NO_STACK_CASE)
    if len(zfns) < 3:
        sys.exit(f"found {len(zfns)} lowered zfns in {NO_STACK_IR}: the case shape changed")
    if VOID_ZFN not in zfns:
        sys.exit(f"the no-result control {NO_STACK_CASE}.{VOID_ZFN} is missing: the case shape changed")

    heads: dict[str, tuple[int, int]] = {}
    saw_occupying_result = [False]
    for name, params in sorted(zfns.items()):
        readings: list[str] = []
        check_region_attrs(name, params, faults, readings, heads, void_zfn=VOID_ZFN, saw_occupying_result=saw_occupying_result)
        params_param = params[len(params) + PARAMS_POS]
        align = ALIGN.search(params_param)
        align_value = int(align.group(1)) if align is not None else None
        if align_value != 1:
            faults.append(f"{name}: no-stack params parameter has align {align_value}, expected the erased 1")
        if DEREF.search(params_param) is not None or DEREF_OR_NULL.search(params_param) is not None:
            faults.append(f"{name}: no-stack params parameter claims an extent: {params_param}")
        if NONNULL.search(params_param) is not None:
            faults.append(f"{name}: nullable params parameter claims nonnull: {params_param}")
        readings.append(f"params=align {align_value} no-extent")
        print(f"{name}: {' '.join(readings)}")

    # One head type governs one compilation, so every zfn in the case must read the same pair; a
    # per-zfn value would mean the number was taken from the caller instead of the head's type.
    distinct_heads = sorted(set(heads.values()))
    print(f"no-stack head (align, extent) pairs: {distinct_heads}")
    if len(distinct_heads) != 1:
        faults.append(f"the no-stack case's zfns disagree on the head: {distinct_heads}")
    if not saw_occupying_result[0]:
        faults.append("no zfn in the no-stack case returns a result that occupies bytes: the extent half proves nothing")


def check_stack_case(faults: list[str]) -> None:
    STACK_IR.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((STACK_CASE,), "work/log/gate-zfn-abi-attrs/stack", extra_flags=f"--verbose-llvm-ir={STACK_IR}")
    pins.require_pass()
    zfns = lowered_zfns(STACK_IR.read_text(errors="replace"), STACK_CASE)
    expected_names = set(STACK_PARAMS_EXPECT) | set(STACK_CASE_NO_PARAMS)
    missing = sorted(expected_names - set(zfns))
    unexpected = sorted(set(zfns) - expected_names)
    if missing or unexpected:
        sys.exit(
            f"stack-param case lowered zfns disagree with the expected shape: "
            f"missing {missing}, unexpected {unexpected}: found {sorted(zfns)}"
        )

    heads: dict[str, tuple[int, int]] = {}
    saw_occupying_result = [False]
    for name in sorted(expected_names):
        params = zfns[name]
        readings: list[str] = []
        check_region_attrs(name, params, faults, readings, heads, void_zfn=None, saw_occupying_result=saw_occupying_result)
        params_param = params[len(params) + PARAMS_POS]
        align = ALIGN.search(params_param)
        align_value = int(align.group(1)) if align is not None else None
        if align_value is None:
            faults.append(f"{name}: the params parameter states no alignment")
            readings.append("params=align-none")
            continue
        if NONNULL.search(params_param) is not None:
            faults.append(f"{name}: nullable params parameter claims nonnull: {params_param}")
        if READONLY.search(params_param) is None:
            faults.append(f"{name}: const params parameter lost readonly: {params_param}")
        expected = STACK_PARAMS_EXPECT.get(name)
        if expected is None:
            if align_value != 1:
                faults.append(f"{name}: params without a stack tuple has align {align_value}, expected 1")
            if DEREF.search(params_param) is not None or DEREF_OR_NULL.search(params_param) is not None:
                faults.append(f"{name}: params without a stack tuple claims an extent: {params_param}")
            readings.append(f"params=align {align_value} no-extent")
        else:
            want_align, want_extent = expected
            if align_value != want_align:
                faults.append(f"{name}: params align {align_value}, expected {want_align}")
            if DEREF.search(params_param) is not None:
                faults.append(f"{name}: params claims an absolute dereferenceable extent: {params_param}")
            or_null = DEREF_OR_NULL.search(params_param)
            if or_null is None:
                faults.append(f"{name}: params states no dereferenceable_or_null extent: {params_param}")
            else:
                extent = int(or_null.group(1))
                if extent != want_extent:
                    faults.append(f"{name}: params dereferenceable_or_null extent {extent}, expected {want_extent}")
                if extent == 0 or extent % want_align != 0:
                    faults.append(f"{name}: params extent {extent} is not a multiple of align {want_align}")
                readings.append(f"params=align {align_value} dereferenceable_or_null {extent}")
        print(f"{name}: {' '.join(readings)}")

    distinct_heads = sorted(set(heads.values()))
    print(f"stack-case head (align, extent) pairs: {distinct_heads}")
    if len(distinct_heads) != 1:
        faults.append(f"the stack case's zfns disagree on the head: {distinct_heads}")
    if not saw_occupying_result[0]:
        faults.append("no zfn in the stack case returns a result that occupies bytes: the extent half proves nothing")


def main() -> int:
    faults: list[str] = []
    check_no_stack_case(faults)
    check_stack_case(faults)
    if faults:
        sys.exit("hidden-parameter ABI attributes broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
