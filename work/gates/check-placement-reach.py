#!/usr/bin/env python3
"""Check that every call-result, block-parameter and resume-value placement is reachable.

Call-result placement has three sources: `direct` here means caller-result delegation (the callee
writes the caller's hidden result location; no slot, load or store is allocated for the result),
`stack` is a typed pointer into the single shared entry-zone alloca for `.stack` sites, and `frame`
is a locals slot for a read crossing a suspension. Every runtime-bit non-delegated site is counted,
including a site with no laid-down reader (it still owns a stack/frame result pointer). The callee's
own `ret_ptr` ret location is counted by `ret-location-placement`: `direct` redirects every
use to the hidden result location, `frame` reserves one `ret_slot` locals slot and copies it
at terminal `ret_load`.

A block parameter - a materialized container join, a synthetic loop-switch head, or a
stack-parameter merge - takes `direct` (no slot) or `frame` (a spill slot) with no stack
placement; a yield resume value takes `direct` (the driver-written payload) or `frame` (the
resume save slot). The per-site
`*_bytes` fields sum delivered result types; `call-result-placement` additionally reports `stack_alloca_count`,
`stack_alloca_bytes` and `stack_alloca_align` for the one shared `.stack` alloca so union reuse is
distinguishable from the per-site byte sum.

The exact pins cover the cases whose placement counts changed with the caller-result convergence
and ret-location split: conditional return, store-target shapes, loop-switch dispatch operands,
thread-local destinations, early-writing callees with their own frame result slots, a two-site
shared stack alloca, and a no-reader site whose slot is still allocated for its aligned result
pointer. A second pin group covers the callee-side ret-location decision: framed early writes
(plain, tagged union, field pointer, cancel before copy) and direct terminal-only returns.

Blind spots, by construction:
  * the gate proves a placement is reachable, not that it is chosen whenever it applies;
  * counts are trusted to describe the lowering decisions, except the shared stack alloca size and
    alignment, which are cross-checked against the callees' result-pointer attributes and the
    caller's emitted alloca in the pre-optimization IR;
  * exact pins cover a small set of representative shapes, while corpus-wide counts live in
    `docs/perf-baseline.md`.

Usage:
    python3 work/gates/check-placement-reach.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins, sum_event_fields  # noqa: E402 (sibling helper, located by its own marker)

CASES = (
    "zcall-result-placement",
    "block-param-placement",
    "resume-value-placement",
    "loop-switch-head-placement",
    "switch-continue-call-result-operand",
    "switch-continue-call-result-operand-cross-suspend",
    "switch-continue-call-result-operand-outside-loop",
    "switch-continue-resume-value-operand",
    "switch-continue-resume-value-operand-cross-suspend",
    "zcall-try-after-later-call",
    "zcall-operand-read-direct",
    "zfor-pointer-operand-cross-suspend",
    "zcall-store-delivery-prologue-stable",
    "zcall-store-delivery-param-target",
    "zcall-store-delivery-param-target-loop",
    "zcall-store-delivery-derived-param-field",
    "zcall-store-delivery-derived-param-cast",
    "zcall-store-delivery-derived-index",
    "zcall-store-delivery-derived-index-runtime",
    "zcall-store-delivery-derived-field",
    "zcall-store-delivery-rewritten-cell",
    "zcall-store-delivery-global-target",
    "zcall-store-delivery-global-field",
    "zcall-store-delivery-threadlocal-target",
    "zcall-store-delivery-threadlocal-field",
    "zcall-threadlocal-folded-const",
    "zcall-store-delivery-threadlocal-cross-thread",
    "zcall-threadlocal-frozen-arg",
    "zcall-store-delivery-conditional-store",
    "zcall-store-delivery-ordered-store",
    "zcall-store-delivery-packed-field",
    "zcall-store-delivery-under-aligned-pointer",
    "zcall-store-delivery-vector-elem",
    "zcall-result-conditional-return",
    "zcall-result-early-write",
    "zcall-result-early-write-internal",
    "zcall-result-early-write-internal-compositor",
    "zcall-result-stack-shared",
    "zcall-result-no-reader",
    "zcall-nested-args-order",
    "zcall-nested-chain-stack",
    "ret-location-union-early-write",
    "ret-location-field-pointer-cross-suspend",
    "ret-location-terminal-direct",
    "ret-location-mixed-ret",
    "ret-location-cancel-before-copy",
    "ret-location-direct-resume-snapshot",
    "ret-location-delegated-resume-snapshot",
    "ret-location-yield-field-frame",
)
RUN_ROOT = "work/log/gate-placement-reach"
VALUE = r"%[-A-Za-z$._0-9]+"
CALL_RESULT_PLACEMENTS = ("direct", "stack", "frame")
CALL_RESULT_FIELDS = (
    "direct",
    "stack",
    "frame",
    "direct_bytes",
    "stack_bytes",
    "frame_bytes",
    "stack_alloca_count",
    "stack_alloca_bytes",
    "stack_alloca_align",
)
CONTAINER_PLACEMENTS = ("direct", "frame")
BLOCK_PARAM_FIELDS = ("direct", "frame", "direct_bytes", "frame_bytes")
RESUME_VALUE_PLACEMENTS = ("direct", "frame")
CALL_RESULT_LINE = re.compile(
    r"call-result-placement: func=\d+ total=\d+ direct=(\d+) stack=(\d+) frame=(\d+)"
    r" direct_bytes=(\d+) stack_bytes=(\d+) frame_bytes=(\d+)"
    r" stack_alloca_count=(\d+) stack_alloca_bytes=(\d+) stack_alloca_align=(\d+)"
)
RET_LOCATION_LINE = re.compile(
    r"ret-location-placement: func=\d+ total=\d+ direct=(\d+) frame=(\d+)"
    r" direct_bytes=(\d+) frame_bytes=(\d+)"
)
CONTAINER_LINE = re.compile(
    r"block-param-placement: func=\d+ total=\d+ direct=(\d+) frame=(\d+)"
    r" direct_bytes=(\d+) frame_bytes=(\d+)"
)
RESUME_VALUE_LINE = re.compile(r"resume-value-placement: func=\d+ total=\d+ direct=(\d+) frame=(\d+)")
REGISTER_VALUE_LINE = re.compile(r"register-value-placement: func=\d+ total=\d+ direct=(\d+) frame=(\d+)")
EXACT_SHAPES = (
    ("switch-continue-call-result-operand", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("switch-continue-call-result-operand-cross-suspend", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 1}),
    # The two source joins (one direct 4-byte, one framed 4-byte) plus the direct 8-byte merge
    # block parameter of the stack-parameter zcall site in `crossing`.
    ("block-param-placement", CONTAINER_LINE, BLOCK_PARAM_FIELDS,
     {"direct": 2, "frame": 1, "direct_bytes": 12, "frame_bytes": 4}),
    ("loop-switch-head-placement", CONTAINER_LINE, BLOCK_PARAM_FIELDS,
     {"direct": 1, "frame": 0, "direct_bytes": 4, "frame_bytes": 0}),
    ("switch-continue-call-result-operand-outside-loop", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("switch-continue-resume-value-operand", RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS,
     {"direct": 1, "frame": 0}),
    ("switch-continue-resume-value-operand-cross-suspend", RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS,
     {"direct": 1, "frame": 1}),
    ("zcall-try-after-later-call", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 0, "frame": 1}),
    ("zcall-operand-read-direct", REGISTER_VALUE_LINE, ("direct", "frame"),
     {"direct": 3, "frame": 0}),
    ("zfor-pointer-operand-cross-suspend", REGISTER_VALUE_LINE, ("direct", "frame"),
     {"direct": 22, "frame": 3}),
    ("zcall-store-delivery-prologue-stable", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-param-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-param-target-loop", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-derived-param-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 2, "frame": 0}),
    ("zcall-store-delivery-derived-param-cast", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-derived-index", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-derived-index-runtime", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-rewritten-cell", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 2, "frame": 0}),
    ("zcall-store-delivery-derived-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-global-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-global-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-threadlocal-target", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-threadlocal-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-threadlocal-folded-const", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-threadlocal-cross-thread", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-threadlocal-frozen-arg", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 1, "stack": 0, "frame": 0}),
    ("zcall-store-delivery-conditional-store", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-ordered-store", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-result-conditional-return", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 2, "frame": 0}),
    ("zcall-store-delivery-packed-field", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-under-aligned-pointer", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-store-delivery-vector-elem", CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS,
     {"direct": 0, "stack": 1, "frame": 0}),
    ("zcall-result-early-write", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 1, "stack": 1, "frame": 0, "direct_bytes": 8, "stack_bytes": 8,
      "frame_bytes": 0, "stack_alloca_count": 1, "stack_alloca_bytes": 8,
      "stack_alloca_align": 4}),
    ("zcall-result-early-write-internal", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 1, "stack": 0, "frame": 0, "direct_bytes": 8, "stack_bytes": 0,
      "frame_bytes": 0, "stack_alloca_count": 0, "stack_alloca_bytes": 0,
      "stack_alloca_align": 0}),
    ("zcall-result-early-write-internal-compositor", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 1, "stack": 1, "frame": 0, "direct_bytes": 8, "stack_bytes": 4,
      "frame_bytes": 0, "stack_alloca_count": 1, "stack_alloca_bytes": 4,
      "stack_alloca_align": 4}),
    ("zcall-result-stack-shared", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 0, "stack": 2, "frame": 0, "stack_bytes": 10, "stack_alloca_count": 1,
      "stack_alloca_bytes": 8, "stack_alloca_align": 8}),
    ("zcall-result-no-reader", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 0, "stack": 1, "frame": 0, "stack_bytes": 8, "stack_alloca_count": 1,
      "stack_alloca_bytes": 8, "stack_alloca_align": 8}),
    # The first nested argument's result crosses the second argument's suspension (frame); the
    # second argument and the outer result are read in the same segment (stack, one shared alloca).
    ("zcall-nested-args-order", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 0, "stack": 2, "frame": 1, "direct_bytes": 0, "stack_bytes": 8,
      "frame_bytes": 4, "stack_alloca_count": 1, "stack_alloca_bytes": 4,
      "stack_alloca_align": 4}),
    # Innermost-first chain: each result is read before the next zcall, so all three are stack.
    ("zcall-nested-chain-stack", CALL_RESULT_LINE, CALL_RESULT_FIELDS,
     {"direct": 0, "stack": 3, "frame": 0, "direct_bytes": 0, "stack_bytes": 12,
      "frame_bytes": 0, "stack_alloca_count": 1, "stack_alloca_bytes": 4,
      "stack_alloca_align": 4}),
)
RET_LOCATION_FIELDS = ("direct", "frame", "direct_bytes", "frame_bytes")
RET_LOCATION_SHAPES = (
    ("zcall-result-early-write", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("zcall-result-early-write-internal", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("zcall-result-early-write-internal-compositor", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("ret-location-union-early-write", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("ret-location-field-pointer-cross-suspend", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("ret-location-terminal-direct", {"direct": 1, "frame": 0, "direct_bytes": 8, "frame_bytes": 0}),
    ("ret-location-mixed-ret", {"direct": 1, "frame": 0, "direct_bytes": 8, "frame_bytes": 0}),
    ("ret-location-cancel-before-copy", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    # A field-initializer `@yield()` keeps the result location framed: its ret_ptr field chain
    # reaches the suspension, so the terminal ret_load copies from ret_slot.
    ("ret-location-yield-field-frame", {"direct": 0, "frame": 1, "direct_bytes": 0, "frame_bytes": 8}),
    ("ret-location-direct-resume-snapshot", {"direct": 1, "frame": 0, "direct_bytes": 8, "frame_bytes": 0}),
    ("ret-location-delegated-resume-snapshot", {"direct": 1, "frame": 0, "direct_bytes": 8, "frame_bytes": 0}),
)


def count_totals(pins, case: str, pattern: re.Pattern, fields: int) -> list[int]:
    """Sum one case's count line, failing when the line the gate depends on was not printed."""
    totals, seen = sum_event_fields(pins.text(case), pattern, fields)
    if not seen:
        sys.exit(f"no counts in the pins for {case}: is the lowering still printing it?")
    return totals


STACK_ALLOCA = re.compile(r"^\s*(%[-A-Za-z$._0-9]+) = alloca \[(\d+) x i8\], align (\d+)$", re.M)
DEFINE = re.compile(r"^define [^\n]*@([^\s(]+)\(([^\n]*)\)[^\n]*\{$", re.M)
CALL_ZFN = re.compile(r"\bcall [^@\n]*@([^\s(]+)\(([^)]*)\)")
VALUE_TOKEN = re.compile(r"(%[-A-Za-z$._0-9]+|null)\s*$")


def split_commas(text: str) -> list[str]:
    parts: list[str] = []
    depth = 0
    start = 0
    for index, char in enumerate(text):
        if char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
        elif char == "," and depth == 0:
            parts.append(text[start:index].strip())
            start = index + 1
    tail = text[start:].strip()
    if tail:
        parts.append(tail)
    return parts


def result_align_from_params(params: list[str]) -> int:
    if len(params) < 4:
        return 0
    result_param = params[-2]
    match = re.search(r"\balign (\d+)\b", result_param)
    return int(match.group(1)) if match is not None else 1


def ir_stack_alloca_pairs(ir: str, case: str) -> set[tuple[int, int]]:
    """Map each emitted stack result alloca's byte size to the max callee result alignment.

    The hidden result pointer is the second-to-last parameter of every lowered zfn. A result
    pointer passed directly from a caller's `alloca [N x i8]` names a stack result site; the shared
    alloca's alignment must equal the strictest result alignment among those call sites.
    """
    zfn_align: dict[str, int] = {}
    defines: list[tuple[int, int, str, str]] = []
    for match in DEFINE.finditer(ir):
        symbol = match.group(1)
        body_start = ir.find("\n", match.end()) + 1
        body_end = ir.find("\n}\n", match.end())
        if body_end < 0:
            continue
        params = split_commas(match.group(2))
        align = result_align_from_params(params)
        if align == 0:
            continue
        zfn_align[symbol] = align
        defines.append((body_start, body_end, symbol, ir[body_start:body_end]))
    pairs: set[tuple[int, int]] = set()
    faults: list[str] = []
    for _, _, owner, body in defines:
        allocas = {match.group(1): (int(match.group(2)), int(match.group(3))) for match in STACK_ALLOCA.finditer(body)}
        if not allocas:
            continue
        expected: dict[str, int] = {name: 0 for name in allocas}
        for line in body.splitlines():
            call = CALL_ZFN.search(line)
            if call is None:
                continue
            align = zfn_align.get(call.group(1), 0)
            if align == 0:
                continue
            args = split_commas(call.group(2))
            if len(args) < 4:
                continue
            token = VALUE_TOKEN.search(args[-2])
            if token is None:
                continue
            name = token.group(1)
            if name in expected:
                expected[name] = max(expected[name], align)
        for name, (size_bytes, alloca_align) in allocas.items():
            if expected[name] == 0:
                continue
            if alloca_align != expected[name]:
                faults.append(
                    f"{case}: {owner} {name} alloca align {alloca_align} != site max abiAlignment {expected[name]}"
                )
            pairs.add((size_bytes, expected[name]))
    if faults:
        sys.exit("; ".join(faults))
    return pairs


def switch_head_phi_faults(pins, case: str) -> list[str]:
    """Check that a loop-switch head is a block-parameter phi and owns no storage alloca."""
    faults: list[str] = []
    ir_path = pins.run_dir / f"t_{case}.pre.ll"
    if not ir_path.is_file():
        return [f"{case}: missing pre-optimization IR {ir_path}"]
    ir = ir_path.read_text(errors="replace")
    match = re.search(r"^define [^\n]*@" + re.escape(case) + r"\.machine\([^\n]*\{$", ir, re.M)
    if match is None:
        return [f"{case}: missing machine definition in {ir_path}"]
    end = ir.find("\n}\n", match.end())
    if end < 0:
        return [f"{case}: machine definition never closes"]
    body = ir[match.end():end]
    if re.search(r"\balloca\b", body) is not None:
        faults.append(f"{case}: a loop-switch storage alloca survived")
    phi_heads: dict[str, int] = {}
    for line in body.splitlines():
        phi = re.match(r"^\s*(" + VALUE + r")\s*=\s*phi\s+i32\b(.*)$", line)
        if phi is not None:
            phi_heads[phi.group(1)] = len(re.findall(r"\[[^\]]+\]", phi.group(2)))
        switch = re.match(r"^\s*switch\s+i32\s+(" + VALUE + r"),", line)
        if switch is not None and phi_heads.get(switch.group(1), 0) >= 2:
            return faults
    faults.append(f"{case}: no block-parameter phi with multiple incoming edges feeds the loop switch")
    return faults


def alloca_faults(pins, case: str) -> list[str]:
    """Check the shared stack alloca accounting on every call-result line of one case."""
    faults: list[str] = []
    ir_path = pins.run_dir / f"t_{case}.pre.ll"
    if not ir_path.is_file():
        return [f"{case}: missing pre-optimization IR {ir_path}"]
    valid_pairs = ir_stack_alloca_pairs(ir_path.read_text(errors="replace"), case)
    for match in CALL_RESULT_LINE.finditer(pins.text(case)):
        direct, stack, frame, direct_bytes, stack_bytes, frame_bytes, count, bytes_, align = map(
            int, match.groups()
        )
        if count != (1 if stack > 0 else 0):
            faults.append(
                f"{case}: stack sites={stack} but stack_alloca_count={count}"
            )
        if stack > 0:
            if bytes_ == 0 or align == 0:
                faults.append(f"{case}: stack sites={stack} but shared alloca bytes={bytes_} align={align}")
            if bytes_ > stack_bytes:
                faults.append(
                    f"{case}: shared alloca bytes={bytes_} exceed per-site stack_bytes={stack_bytes}"
                )
            if (bytes_, align) not in valid_pairs:
                faults.append(
                    f"{case}: shared alloca [{bytes_} x i8] align {align} does not match the "
                    f"callee result max alignment in IR (valid pairs={sorted(valid_pairs)})"
                )
        elif bytes_ != 0 or align != 0:
            faults.append(f"{case}: no stack sites but shared alloca bytes={bytes_} align={align}")
    return faults


def main() -> int:
    pins = run_pins(CASES, RUN_ROOT, exact=True, extra_env={"ZIG_CO_IR": "pre"})
    pins.require_pass()
    gaps: list[str] = []
    faults: list[str] = []
    for case, pattern, names in (
        (CASES[0], CALL_RESULT_LINE, CALL_RESULT_PLACEMENTS),
        (CASES[2], RESUME_VALUE_LINE, RESUME_VALUE_PLACEMENTS),
    ):
        totals = count_totals(pins, case, pattern, len(names))
        summary = " ".join(f"{name}={count}" for name, count in zip(names, totals))
        print(f"{case}: {summary} total={sum(totals)}")
        gaps += [f"{case}:{name}" for name, count in zip(names, totals) if count == 0]
    faults += switch_head_phi_faults(pins, CASES[3])
    for case, pattern, names, want in EXACT_SHAPES:
        totals = count_totals(pins, case, pattern, len(names))
        got = dict(zip(names, totals))
        print(f"{case}: " + " ".join(f"{name}={got[name]}" for name in names))
        for name, expected in want.items():
            if got[name] != expected:
                faults.append(f"{case}: {name}={got[name]}, want {expected}")
    for case, want in RET_LOCATION_SHAPES:
        totals = count_totals(pins, case, RET_LOCATION_LINE, len(RET_LOCATION_FIELDS))
        got = dict(zip(RET_LOCATION_FIELDS, totals))
        print(f"{case}: ret-location " + " ".join(f"{name}={got[name]}" for name in RET_LOCATION_FIELDS))
        for name, expected in want.items():
            if got[name] != expected:
                faults.append(f"{case}: ret-location {name}={got[name]}, want {expected}")
    for case in CASES:
        faults += alloca_faults(pins, case)
    pointer_events = len(
        re.findall(
            r"live-across-suspend: func=\d+ kind=register_value\b",
            pins.text("zfor-pointer-operand-cross-suspend"),
        )
    )
    print(f"zfor-pointer-operand-cross-suspend: register_value_events={pointer_events}")
    if pointer_events != 1:
        faults.append(
            "zfor-pointer-operand-cross-suspend: expected one register-value crossing event, "
            f"got {pointer_events}"
        )
    if gaps:
        sys.exit(f"placement gap: no slot reached {', '.join(gaps)}")
    if faults:
        sys.exit("placement shape broken: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
