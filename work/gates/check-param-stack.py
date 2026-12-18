#!/usr/bin/env python3
"""Check the stack-passed parameter path in the pre-optimization and optimized IR.

The stack-passed tuple is a per-drive stack object reached through the hidden fourth `params`
argument. Nothing in a program's result distinguishes a shared storage alloca from a per-site one,
a single merged call from separate setup/resume calls, or a folded pointer slot from a spilled one;
the module text is the evidence.

Pre-optimization pins (`zstack-param-values`, `zstack-param-only-empty`, `zstack-param-opt`,
`zstack-param-spawn-zfn`):
  * `caller` has two non-empty sites whose tuples differ in size and alignment: the shared storage
    alloca is the maximum size (24) with the independent maximum alignment (16), and the params
    pointer slot is one `alloca ptr`;
  * each non-empty site stores its tuple pointer into the slot before the merge and `null` on the
    resume path, then loads the slot once for its single call; the empty-tuple site passes the
    typed `null` directly and touches neither the slot nor the shared storage;
  * a function whose only sites are empty tuples has no `alloca ptr` and no byte-array storage
    alloca beyond the call-result `.stack` slots its own result sites own;
  * a zfn host spawning a stack-parameter callee inside a loop owns one per-site tuple alloca,
    writes its fields, and passes it as the fourth argument of the first drive.

Optimized pins (`zstack-param-opt` under `-OReleaseFast` and `-OReleaseSmall`):
  * the pointer slot alloca is gone and its value is a `phi ptr` choosing the tuple address on the
    first-drive path and `null` on the resume path;
  * the non-inlined callee keeps one call site and receives that register value;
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
PHI_PTR = re.compile(r"^\s*" + VALUE + r"\s*=\s*phi ptr [^\n]*null", re.M)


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
    slot_match = ALLOCA_PTR.search(body)
    if slot_match is None:
        return [f"{case}: no `alloca ptr` for the shared params pointer slot"]
    slot = slot_match.group(1)
    loads = [m.group(1) for m in LOAD_PTR.finditer(body) if m.group(2) == slot]
    stores = [(m.group(1).strip(), m.group(1)) for m in STORE_PTR.finditer(body) if m.group(2) == slot]
    null_stores = [m for m in STORE_PTR.finditer(body) if m.group(2) == slot and m.group(1).strip() == "null"]
    value_stores = [m for m in STORE_PTR.finditer(body) if m.group(2) == slot and m.group(1).strip() != "null"]
    if len(loads) != len(callees):
        faults.append(f"{case}: {len(loads)} load(s) of params slot {slot}, expected {len(callees)}")
    if len(null_stores) != len(callees):
        faults.append(f"{case}: {len(null_stores)} null store(s) into params slot {slot}, expected {len(callees)}")
    if len(value_stores) != len(callees):
        faults.append(f"{case}: {len(value_stores)} tuple-pointer store(s) into params slot {slot}, expected {len(callees)}")
    if len(stores) != 2 * len(callees):
        faults.append(f"{case}: {len(stores)} total store(s) into params slot {slot}, expected {2 * len(callees)}")
    for callee in callees:
        calls = call_arguments(body, f"{case}.{callee}")
        if len(calls) != 1:
            faults.append(f"{case}: found {len(calls)} calls to {callee}, expected one merged call")
            continue
        last = calls[0][-1]
        if last not in loads:
            faults.append(f"{case}: {callee} fourth argument {last} is not a load from the params slot")
    for callee in empty:
        calls = call_arguments(body, f"{case}.{callee}")
        if len(calls) != 1:
            faults.append(f"{case}: found {len(calls)} calls to empty-tuple callee {callee}, expected one")
            continue
        if calls[0][-1] != "null":
            faults.append(f"{case}: empty-tuple callee {callee} fourth argument is {calls[0][-1]}, expected null")
    return faults


def worker_call_result_allocas(log: str) -> int:
    """Sum call-result stack allocas only inside the call-site-bearing worker's log segment.

    Placement lines carry no `func=` field: a function's placement block is the run of lines
    ending at its `emit: func=N` line. This pin has one zcall-bearing zfn (the worker); the other
    zfns only yield. Scope the sum to that function instead of summing every `call-result-placement`
    line in the whole compile log.
    """
    z_call_counts: dict[str, int] = {}
    for match in re.finditer(r"z-inst-counts: func=(\d+).*?\bz_call=(\d+)\b", log):
        z_call_counts[match.group(1)] = int(match.group(2))
    blocks: dict[str, list[str]] = {}
    pending: list[str] = []
    for line in log.splitlines():
        emit = re.search(r"\bemit: func=(\d+)\b", line)
        if emit is not None:
            blocks[emit.group(1)] = pending
            pending = []
        else:
            pending.append(line)
    callers = [func for func in blocks if z_call_counts.get(func, 0) > 0]
    if len(callers) != 1:
        sys.exit(
            "zstack-param-only-empty: expected exactly one call-site-bearing zfn (worker), "
            f"found {len(callers)}"
        )
    return sum(
        int(match.group(1))
        for line in blocks[callers[0]]
        for match in re.finditer(r"call-result-placement: .*? stack_alloca_count=(\d+)", line)
    )


def pre_checks(pins) -> list[str]:
    faults: list[str] = []
    values_ir = (pins.run_dir / "t_zstack-param-values.pre.ll").read_text(errors="replace")
    caller = function_body(values_ir, "zstack-param-values.caller")
    if re.search(r"alloca \[24 x i8\], align 16", caller) is None:
        faults.append("zstack-param-values.caller: shared storage is not the max-size/max-align [24 x i8] align 16")
    faults += check_non_empty_sites(caller, "zstack-param-values", ("big_leaf", "vec_leaf"), ("empty_leaf",))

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

    opt_ir = (pins.run_dir / "t_zstack-param-opt.pre.ll").read_text(errors="replace")
    opt_worker = function_body(opt_ir, "zstack-param-opt.worker")
    if ALLOCA_BYTES.search(opt_worker) is None:
        faults.append("zstack-param-opt.worker: missing the shared StackParams storage alloca")
    faults += check_non_empty_sites(opt_worker, "zstack-param-opt", ("keep_leaf", "inline_leaf"), ())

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
        faults.append(f"{mode}: the params pointer slot alloca survived optimization")
    if PHI_PTR.search(worker) is None:
        faults.append(f"{mode}: the params argument is not folded into a phi with null")
    keep_calls = call_arguments(worker, f"{OPT_CASE}.keep_leaf")
    if len(keep_calls) != 1:
        faults.append(f"{mode}: {len(keep_calls)} calls to noinline keep_leaf in worker, expected 1")
    elif keep_calls[0][-1] == "null":
        faults.append(f"{mode}: keep_leaf receives null on the only call path")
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
    print("param-stack: pre-opt slot/storage/single-call and optimized phi/one-copy pins hold")
    return 0


if __name__ == "__main__":
    sys.exit(main())
