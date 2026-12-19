#!/usr/bin/env python3
"""Check the stack-passed parameter path in the pre-optimization and optimized IR.

The stack-passed tuple is a per-drive stack object reached through the hidden fourth `params`
argument. Nothing in a program's result distinguishes a shared storage alloca from a per-site one,
a single merged call from separate setup/resume calls, or a block-parameter phi from a memory slot;
the module text is the evidence.

Pre-optimization pins (`zstack-param-values`, `zstack-param-only-empty`, `zstack-param-opt`,
`zstack-param-spawn-zfn`):
  * `caller` has two non-empty sites whose tuples differ in size and alignment: the shared storage
    alloca is the maximum size (24) with the independent maximum alignment (16); no `alloca ptr`
    for a params pointer slot exists;
  * each non-empty site's merge `z_label(?*const anyopaque)` lowers to a `phi ptr` choosing the
    tuple pointer on setup and `null` on resume, and the single call takes that phi directly; the
    empty-tuple site passes the typed `null` directly and touches neither the merge nor storage;
  * the two non-empty merge labels are materialized block parameters: `block-param-placement`
    counts both in `direct` with `frame=0` and no `block-param-load`, while empty-only sites have
    no merge entry and no placement line;
  * a function whose only sites are empty tuples has no `alloca ptr` and no byte-array storage
    alloca beyond the call-result `.stack` slots its own result sites own;
  * a zfn host spawning a stack-parameter callee inside a loop owns one per-site tuple alloca,
    writes its fields, and passes it as the fourth argument of the first drive.

Optimized pins (`zstack-param-opt` under `-OReleaseFast` and `-OReleaseSmall`):
  * no params pointer slot alloca exists, and the non-inlined callee still receives the `phi ptr`
    merge value directly with one call site;
  * the inlineable callee's body is present once (one `shl i32`), never duplicated into two inline
    copies by two call sites.

Usage:
    python3 work/gates/check-param-stack.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-param-stack"
PRE_CASES = ("zstack-param-values", "zstack-param-only-empty", "zstack-param-opt", "zstack-param-spawn-zfn")
OPT_CASE = "zstack-param-opt"
VALUE = r"%[-A-Za-z$._0-9]+"
ALLOCA_PTR = re.compile(r"^\s*(" + VALUE + r")\s*=\s*alloca ptr\b", re.M)
ALLOCA_BYTES = re.compile(r"^\s*" + VALUE + r"\s*=\s*alloca \[\d+ x i8\]", re.M)
LOAD_PTR = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load ptr, ptr (" + VALUE + r")\b", re.M)
STORE_PTR = re.compile(r"^\s*store ptr ([^,\n]+), ptr (" + VALUE + r")\b", re.M)
PHI_PTR_NULL = re.compile(r"^\s*(" + VALUE + r")\s*=\s*phi ptr [^\n]*\bnull\b", re.M)
PLACEMENT = re.compile(
    r"block-param-placement: func=\d+ total=(\d+) direct=(\d+) frame=(\d+) "
    r"direct_bytes=(\d+) frame_bytes=(\d+)"
)
BLOCK_PARAM_LOAD = re.compile(r"block-param-load:")


def function_body(ir: str, symbol: str) -> str:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        sys.exit(f"missing the {symbol} definition: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def paren_end(text: str, open_pos: int) -> int:
    depth = 0
    for pos in range(open_pos, len(text)):
        if text[pos] == "(":
            depth += 1
        elif text[pos] == ")":
            depth -= 1
            if depth == 0:
                return pos
    sys.exit("an unterminated call argument list in the IR")


def call_arguments(body: str, symbol: str) -> list[list[str]]:
    marker = f"@{symbol}("
    calls: list[list[str]] = []
    for line in body.splitlines():
        start = line.find(marker)
        if start < 0 or " = call " not in line:
            continue
        open_pos = start + len(marker) - 1
        end = paren_end(line, open_pos)
        text = line[open_pos + 1:end]
        parts: list[str] = []
        depth = 0
        part_start = 0
        for pos, char in enumerate(text):
            if char in "({[":
                depth += 1
            elif char in ")}]":
                depth -= 1
            elif char == "," and depth == 0:
                parts.append(text[part_start:pos].strip())
                part_start = pos + 1
        tail = text[part_start:].strip()
        if tail:
            parts.append(tail)
        calls.append([part.split()[-1] for part in parts if part])
    return calls


def check_non_empty_sites(body: str, case: str, callees: tuple[str, ...], empty: tuple[str, ...]) -> list[str]:
    faults: list[str] = []
    if ALLOCA_PTR.search(body) is not None:
        faults.append(f"{case}: a params pointer slot `alloca ptr` survived")
    phis = {m.group(1): m.group(0) for m in PHI_PTR_NULL.finditer(body)}
    if len(phis) != len(callees):
        faults.append(f"{case}: {len(phis)} block-param phi ptr(s), expected {len(callees)}")
    for callee in callees:
        calls = call_arguments(body, f"{case}.{callee}")
        if len(calls) != 1:
            faults.append(f"{case}: found {len(calls)} calls to {callee}, expected one merged call")
            continue
        last = calls[0][-1]
        if last not in phis:
            faults.append(f"{case}: {callee} fourth argument {last} is not a block-param phi ptr")
    for callee in empty:
        calls = call_arguments(body, f"{case}.{callee}")
        if len(calls) != 1:
            faults.append(f"{case}: found {len(calls)} calls to empty-tuple callee {callee}, expected one")
            continue
        if calls[0][-1] != "null":
            faults.append(f"{case}: empty-tuple callee {callee} fourth argument is {calls[0][-1]}, expected null")
    return faults

def worker_call_result_allocas(log: str) -> int:
    """Sum call-result stack allocas attributable to the call-site-bearing worker.

    Every placement line carries `func=N`, and `z-inst-counts` names the one zcall-bearing zfn
    (the worker); the other zfns only yield. Sum the worker's `call-result-placement` lines
    directly instead of inferring function ownership from surrounding `emit:` lines, so log
    interleaving or parallel analysis cannot reassign a site to another function.
    """
    z_call_counts: dict[str, int] = {}
    for match in re.finditer(r"z-inst-counts: func=(\d+).*?\bz_call=(\d+)\b", log):
        z_call_counts[match.group(1)] = int(match.group(2))
    callers = [func for func, z_calls in z_call_counts.items() if z_calls > 0]
    if len(callers) != 1:
        sys.exit(
            "zstack-param-only-empty: expected exactly one call-site-bearing zfn (worker), "
            f"found {len(callers)}"
        )
    caller = callers[0]
    return sum(
        int(match.group(2))
        for line in log.splitlines()
        for match in re.finditer(r"call-result-placement: func=(\d+) .*? stack_alloca_count=(\d+)", line)
        if match.group(1) == caller
    )


def check_merge_placement(text: str, case: str, want: tuple[int, int, int, int, int]) -> list[str]:
    placements = [tuple(map(int, match.groups())) for match in PLACEMENT.finditer(text)]
    if placements != [want]:
        return [
            f"{case}: merge block-parameter placements={placements}, want {want} "
            "(two direct 8-byte ?*const anyopaque labels, no frame half)"
        ]
    if BLOCK_PARAM_LOAD.search(text) is not None:
        return [f"{case}: merge block parameters produced a block-param-load"]
    return []


def pre_checks(pins) -> list[str]:
    faults: list[str] = []
    values_ir = (pins.run_dir / "t_zstack-param-values.pre.ll").read_text(errors="replace")
    caller = function_body(values_ir, "zstack-param-values.caller")
    if re.search(r"alloca \[24 x i8\], align 16", caller) is None:
        faults.append("zstack-param-values.caller: shared storage is not the max-size/max-align [24 x i8] align 16")
    faults += check_non_empty_sites(caller, "zstack-param-values", ("big_leaf", "vec_leaf"), ("empty_leaf",))
    faults += check_merge_placement(
        pins.text("zstack-param-values"),
        "zstack-param-values",
        (2, 2, 0, 16, 0),
    )

    empty_ir = (pins.run_dir / "t_zstack-param-only-empty.pre.ll").read_text(errors="replace")
    worker = function_body(empty_ir, "zstack-param-only-empty.worker")
    empty_log = pins.text("zstack-param-only-empty")
    call_result_allocas = worker_call_result_allocas(empty_log)
    if ALLOCA_PTR.search(worker) is not None or len(ALLOCA_BYTES.findall(worker)) != call_result_allocas:
        faults.append(
            "zstack-param-only-empty.worker: empty-tuple sites still allocate params storage or a pointer slot "
            f"(params byte allocas={len(ALLOCA_BYTES.findall(worker))}, call-result allocas={call_result_allocas})"
        )
    for callee in ("one", "two"):
        calls = call_arguments(worker, f"zstack-param-only-empty.{callee}")
        if len(calls) != 1 or calls[0][-1] != "null":
            faults.append(f"zstack-param-only-empty.worker: {callee} does not pass a null params argument")
    if PLACEMENT.search(empty_log) is not None:
        faults.append("zstack-param-only-empty: empty-tuple sites still materialized a merge block parameter")

    opt_ir = (pins.run_dir / "t_zstack-param-opt.pre.ll").read_text(errors="replace")
    opt_worker = function_body(opt_ir, "zstack-param-opt.worker")
    if ALLOCA_BYTES.search(opt_worker) is None:
        faults.append("zstack-param-opt.worker: missing the shared StackParams storage alloca")
    faults += check_non_empty_sites(opt_worker, "zstack-param-opt", ("keep_leaf", "inline_leaf"), ())
    faults += check_merge_placement(
        pins.text("zstack-param-opt"),
        "zstack-param-opt",
        (2, 2, 0, 16, 0),
    )

    spawn_ir = (pins.run_dir / "t_zstack-param-spawn-zfn.pre.ll").read_text(errors="replace")
    spawn_parent = function_body(spawn_ir, "zstack-param-spawn-zfn.parent")
    spawn_calls = call_arguments(spawn_parent, "zstack-param-spawn-zfn.child")
    if len(spawn_calls) != 1:
        faults.append(
            f"zstack-param-spawn-zfn.parent: {len(spawn_calls)} calls to child, expected one first drive"
        )
    elif spawn_calls[0][-1] == "null":
        faults.append("zstack-param-spawn-zfn.parent: first drive passes null instead of the StackParams tuple")
    else:
        tuple_arg = spawn_calls[0][-1]
        if re.search(r"^\s*" + re.escape(tuple_arg) + r"\s*=\s*alloca\b", spawn_parent, re.M) is None:
            faults.append(
                f"zstack-param-spawn-zfn.parent: child fourth argument {tuple_arg} is not a per-site stack alloca"
            )
        else:
            field_ptrs = set(
                re.findall(
                    r"^\s*(" + VALUE + r")\s*=\s*getelementptr inbounds \{[^}]*\}, ptr "
                    + re.escape(tuple_arg)
                    + r", i32 0, i32 \d+",
                    spawn_parent,
                    re.M,
                )
            )
            stored_ptrs = set(
                re.findall(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")\b", spawn_parent, re.M)
            )
            if len(field_ptrs & stored_ptrs) < 2:
                faults.append(
                    "zstack-param-spawn-zfn.parent: the per-site tuple alloca is not written field by field"
                )
    return faults


def opt_checks(pins, mode: str) -> list[str]:
    faults: list[str] = []
    path = pins.run_dir / f"t_{OPT_CASE}.opt.ll"
    if not path.is_file():
        return [f"{mode}: missing optimized module {path}"]
    worker = function_body(path.read_text(errors="replace"), f"{OPT_CASE}.worker")
    if ALLOCA_PTR.search(worker) is not None:
        faults.append(f"{mode}: a params pointer slot alloca survived optimization")
    phis = {m.group(1): m.group(0) for m in PHI_PTR_NULL.finditer(worker)}
    if not phis:
        faults.append(f"{mode}: the params argument is not a block-param phi with null")
    keep_calls = call_arguments(worker, f"{OPT_CASE}.keep_leaf")
    if len(keep_calls) != 1:
        faults.append(f"{mode}: {len(keep_calls)} calls to noinline keep_leaf in worker, expected 1")
    elif keep_calls[0][-1] not in phis:
        faults.append(f"{mode}: keep_leaf fourth argument {keep_calls[0][-1]} is not a block-param phi")
    inline_calls = call_arguments(worker, f"{OPT_CASE}.inline_leaf")
    if inline_calls:
        faults.append(f"{mode}: inline_leaf was not inlined ({len(inline_calls)} call(s))")
    if len(re.findall(r"\bshl i32\b", worker)) != 1:
        faults.append(f"{mode}: inline_leaf's body appears {len(re.findall(r'\bshl i32\b', worker))} times, expected once")
    return faults


def main() -> int:
    faults: list[str] = []
    pre = run_pins(PRE_CASES, RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"}, exact=True)
    pre.require_pass()
    faults += pre_checks(pre)
    for mode, flag in (("releasefast", "-OReleaseFast"), ("releasesmall", "-OReleaseSmall")):
        pins = run_pins(
            (OPT_CASE,),
            f"{RUN_ROOT}/{mode}",
            extra_flags=flag,
            extra_env={"ZIG_CO_IR": "opt"},
            exact=True,
        )
        pins.require_pass()
        faults += opt_checks(pins, mode)
    if faults:
        sys.exit("stack parameter passing shape broken: " + "; ".join(faults))
    print("param-stack: pre-opt slots/merge placements, optimized phi and one-copy pins hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
