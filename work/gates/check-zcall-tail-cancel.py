#!/usr/bin/env python3
"""Check which zcall done paths keep the cancel guard, and that every kept guard is hinted.

A `zcall` done path checks `task.canceling` before running the caller's continuation. The check is
redundant when the continuation is a pure return with no live plain defer or errdefer: both the
cancel arm and the continuation reach the shared done exit, and the drive tail turns `.done` plus
a set flag into `.canceled`. Every other site keeps the guard, because the tail has an observable
effect or a live defer/errdefer with runtime instructions to unwind.

This gate reads the pre-optimization IR of six pins:
  * `tests/zcall-tail-cancel-pure.zig` -- the two admitted pure-return tail shapes are (1) a
    caller-result delegated site whose continuation is a direct `ret`/`ret_safe` naming the site
    (scalar or aggregate), and (2) a zero-width site whose continuation reaches a return that
    stores nothing (a direct `ret`/`ret_safe` or a terminal `ret_load` only when the caller's
    own ret location is `.none`). `root_pure` is the positive control, because its continuation
    runs more calls after the first site; `store_tail` and `store_tail_ptr` are store-delivery
    negative controls: a filled store followed by a load plus `ret` keeps the guard, because the
    continuation contains caller instructions outside the two admitted shapes;
  * `tests/zcall-tail-cancel-cleanup.zig` -- a live `defer` or `errdefer` keeps the guard;
  * `tests/zcall-tail-effect.zig` -- `return zcall callee() + bump()` keeps the guard;
  * `tests/zcall-tail-zero-width-field-runtime-result.zig` -- a zero-width site in a
    runtime-bit composite field initializer ends in a framed `.ret_load` copy, so the guard stays;
  * `tests/zcall-tail-zero-width-discard.zig` -- a discarded zero-width site followed by the
    implicit zero-width return elides the guard even though the ret operand is not the site;
  * `tests/zcall-tail-cleanup-noop.zig` -- a cleanup child whose body has only no-runtime records,
    an empty errdefer whose analysis leaves no cleanup range, or a capturing errdefer whose body
    only queries the capture at comptime (the synthetic `.error_value` is an interned constant,
    not an AIR instruction) elides the guard like a site with no cleanup.

A kept guard branch carries the arm form its site implies, and the gate asserts that form rather
than "one of the two hints". A site with a live defer (plain or errdefer) gives the cancel arm its
own cleanup body: the marker stands at that label's entry (`llvm.assume` with the `cold`
callsite attribute) and the edge carries no weights. A site without one targets the shared
`done_label`, where the normal exit also enters the block, so only the synthesized `{1, 2000}`
weights are safe (the cancel prong `.unlikely`, the continuation `.likely`). Pinning the form is
what keeps either rule from sliding back into the other.

Blind spots, by construction:
  * it reads six cases, so a site shape only another program reaches is not covered;
  * it identifies the guard by the task head's `canceling` field (declaration index 5) and the
    branch that consumes its load; a user `@task().canceling` read in the same function would be
    indistinguishable, and the pins deliberately contain none;
  * it checks the weights the backend receives, not where LLVM eventually places the blocks.

Usage:
    python3 work/gates/check-zcall-tail-cancel.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zcall-tail-cancel"

VALUE = r"%[-A-Za-z$._0-9]+"
TASK_TYPE = re.compile(r'^%"co\.Task\([^\n]*?\)" = type \{ ([^\n]*) \}$', re.M)
LOAD_BOOL = re.compile(r"^\s*(" + VALUE + r") = load i1, ptr (" + VALUE + r")\b")
BR_COND = re.compile(r"^\s*br i1 (" + VALUE + r"), label %([^\s,]+), label %([^\s,]+)")
PROF = re.compile(r"!prof !(\d+)")
WEIGHTS = re.compile(r'^!(\d+) = !\{!"branch_weights"([^}]*)\}$', re.M)
ATTR_GROUP = re.compile(r"^attributes #(\d+) = \{([^}]*)\}", re.M)
ASSUME = re.compile(r"^call void @llvm\.assume\(i1 true\)(?: #(\d+))?")
CANCEL_WEIGHTS = [1, 2000]
# The two arm forms a kept guard can take, named by what the IR must carry.
WEIGHTS_ARM = "weights"
MARKER_ARM = "marker"

# case -> {function: (keeps_guard, arm form)}
EXPECT = {
    "zcall-tail-cancel-pure": {
        "scalar_tail": (False, None),
        "aggregate_tail": (False, None),
        "empty_tail": (False, None),
        "store_tail": (True, WEIGHTS_ARM),
        "store_tail_ptr": (True, WEIGHTS_ARM),
        "root_pure": (True, WEIGHTS_ARM),
    },
    "zcall-tail-cancel-cleanup": {
        "worker": (True, MARKER_ARM),
        "errdefer_worker": (True, MARKER_ARM),
    },
    "zcall-tail-effect": {"worker": (True, WEIGHTS_ARM)},
    "zcall-tail-zero-width-field-runtime-result": {"worker": (True, WEIGHTS_ARM)},
    "zcall-tail-zero-width-discard": {"worker": (False, None)},
    "zcall-tail-cleanup-noop": {
        "worker": (False, None),
        "errdefer_worker": (False, None),
        "errdefer_capture_worker": (False, None),
    },
}


def function_body(ir: str, symbol: str, ir_path: Path) -> str:
    """The text between a function's define line and its closing brace."""
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def split_struct_fields(text: str) -> list[str]:
    """Split a struct field list on top-level commas, keeping quoted type names intact."""
    fields: list[str] = []
    depth = 0
    quoted = False
    start = 0
    for index, char in enumerate(text):
        if char == '"':
            quoted = not quoted
        elif not quoted:
            if char in "{[":
                depth += 1
            elif char in "}]":
                depth -= 1
            elif char == "," and depth == 0:
                fields.append(text[start:index].strip())
                start = index + 1
    fields.append(text[start:].strip())
    return fields


def cancel_field(ir: str) -> int:
    """The declaration index of the task head's boolean `canceling` field in the IR struct."""
    match = TASK_TYPE.search(ir)
    if match is None:
        sys.exit("the IR holds no co.Task type definition: the task head shape changed")
    fields = split_struct_fields(match.group(1))
    hits = [index for index, field in enumerate(fields) if field == "i1"]
    if len(hits) != 1:
        sys.exit(f"the co.Task type has {len(hits)} i1 fields, expected exactly one (canceling): {fields}")
    return hits[0]


def branch_weights(ir: str) -> dict[int, list[int]]:
    """Map each `branch_weights` metadata id to its integer weights."""
    weights: dict[int, list[int]] = {}
    for match in WEIGHTS.finditer(ir):
        values = [int(value) for value in re.findall(r"i32 (-?\d+)", match.group(2))]
        if values:
            weights[int(match.group(1))] = values
    return weights


def cold_marker_at(body: str, label: str, groups: dict[int, str]) -> bool:
    """Whether the named block opens with an assume carrying the cold callsite attribute."""
    lines = body.splitlines()
    for index, line in enumerate(lines):
        if line.strip() != label + ":":
            continue
        for instruction in lines[index + 1:]:
            stripped = instruction.strip()
            if not stripped:
                continue
            match = ASSUME.match(stripped)
            if match is None:
                return False
            group = match.group(1)
            return group is not None and re.search(r"\bcold\b", groups.get(int(group), "")) is not None
        return False
    return False


def guard_shape(
    ir: str,
    symbol: str,
    ir_path: Path,
    field: int,
    weights: dict[int, list[int]],
    groups: dict[int, str],
    form: str | None,
) -> tuple[int, list[str]]:
    """Count the function's cancel-guard loads and check each guard branch's arm form."""
    body = function_body(ir, symbol, ir_path)
    cancel_ptr = re.compile(
        r"^\s*(" + VALUE + r") = getelementptr\b[^\n]*\bptr (" + VALUE + r"), i32 0, i32 " + str(field) + r"\b"
    )
    cancel_ptrs: set[str] = set()
    for line in body.splitlines():
        match = cancel_ptr.match(line)
        if match is not None:
            cancel_ptrs.add(match.group(1))
    cancel_loads: set[str] = set()
    for line in body.splitlines():
        match = LOAD_BOOL.match(line)
        if match is not None and match.group(2) in cancel_ptrs:
            cancel_loads.add(match.group(1))

    faults: list[str] = []
    for line in body.splitlines():
        match = BR_COND.match(line)
        if match is None or match.group(1) not in cancel_loads:
            continue
        # A pure-return site must keep no guard at all; `main` faults on the load count, and there
        # is no arm form to check here.
        if form is None:
            continue
        target = match.group(2)
        marker = cold_marker_at(body, target, groups)
        prof = PROF.search(line)
        if form == MARKER_ARM:
            if prof is not None:
                faults.append(
                    f"{symbol}: cleanup arm carries branch weights, want the cold marker instead: {line.strip()}"
                )
            if not marker:
                faults.append(
                    f"{symbol}: cleanup arm has no cold marker at {target}: the defer's label is not marked cold"
                )
            continue
        if prof is None:
            faults.append(
                f"{symbol}: guard branch has no branch weights, want {CANCEL_WEIGHTS}: a site with no "
                "cleanup body keeps the edge weights"
            )
            continue
        values = weights.get(int(prof.group(1)))
        if values != CANCEL_WEIGHTS:
            faults.append(
                f"{symbol}: guard branch weights {values}, want {CANCEL_WEIGHTS}: {line.strip()}"
            )
        if marker:
            faults.append(
                f"{symbol}: cancel target {target} carries a cold marker, but the arm has no cleanup "
                "body of its own: the normal exit enters that block too"
            )
    return len(cancel_loads), faults


def main() -> int:
    faults: list[str] = []
    # One engine run for every case, so the three compiles overlap; ZIG_CO_IR names the emitted module
    # after the unit, and with no plan every case is its own unit (see check-param-load.py for why
    # this replaces one invocation per case).
    pins = run_pins(tuple(EXPECT), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
    pins.require_pass()
    for case, expected in EXPECT.items():
        ir_path = pins.run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"the IR was not written to {ir_path}: is the engine still asked for the pre module?")
        ir = ir_path.read_text(errors="replace")
        weights = branch_weights(ir)
        groups = {int(match.group(1)): match.group(2) for match in ATTR_GROUP.finditer(ir)}
        field = cancel_field(ir)
        for name, (keeps_guard, form) in expected.items():
            loads, function_faults = guard_shape(ir, f"{case}.{name}", ir_path, field, weights, groups, form)
            faults.extend(function_faults)
            print(f"{case}.{name}: cancel_loads={loads} keeps_guard={keeps_guard} arm={form}")
            if keeps_guard and loads == 0:
                faults.append(f"{case}.{name}: no cancel guard, but the site has an observable tail or cleanup")
            if not keeps_guard and loads != 0:
                faults.append(f"{case}.{name}: {loads} cancel guard load(s), but the site is a pure return")
    if faults:
        sys.exit("zcall cancel guard shape is wrong: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
