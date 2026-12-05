"""Teeth that doctor a gate's own pin run: transcript lines and lowered IR."""

from __future__ import annotations

import importlib.util
import pathlib
import re
import shutil
import sys

from fixtures import Fixtures
from runner import ExpectRed, case

sys.dont_write_bytecode = True


def _copy_run(ctx: Fixtures, gate: str) -> pathlib.Path:
    source = ctx.newest_run(gate)
    shutil.copytree(source, ctx.dir(), dirs_exist_ok=True)
    return ctx.dir()


def _load_gate(ctx: Fixtures, name: str, mod: str):
    path = ctx.tools / name
    spec = importlib.util.spec_from_file_location(mod, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _load_ir_facts(ctx: Fixtures):
    sys.path.insert(0, str(ctx.tools.parent / "lib"))
    import ir_facts
    return ir_facts


def _first_log(root: pathlib.Path, token: str) -> pathlib.Path:
    for path in sorted(root.glob("t_*.c.log")):
        if token in path.read_text(errors="replace"):
            return path
    raise RuntimeError(f"no pin log under {root} reports {token}")


def _drop_event(path: pathlib.Path, token: str) -> None:
    original = path.read_text(errors="replace").splitlines(True)
    lines = [line for line in original if token not in line]
    if len(lines) == len(original):
        raise RuntimeError(f"{path}: no {token} line to remove")
    path.write_text("".join(lines))


def _replace_log(path: pathlib.Path, old: str, new: str) -> None:
    text = path.read_text(errors="replace")
    if old not in text:
        raise RuntimeError(f"{path}: {old} is gone")
    path.write_text(text.replace(old, new, 1))


def _worker_start(lines: list[str], case: str) -> int:
    pattern = re.compile(r"^define [^\n]*@" + re.escape(case) + r"\.worker\([^\n]*\{$")
    start = next((index for index, line in enumerate(lines) if pattern.match(line)), None)
    if start is None:
        raise RuntimeError(f"missing the {case} worker define line")
    return start


def _duplicate_local_load(ir_path: pathlib.Path, case: str) -> None:
    lines = ir_path.read_text(errors="replace").splitlines(True)
    start = _worker_start(lines, case)
    end = next((index for index in range(start + 1, len(lines)) if lines[index] == "}\n"), None)
    if end is None:
        raise RuntimeError(f"{case}: worker body never closes")
    allocas = {
        match.group(1) for line in lines[start + 1:end]
        if (match := re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", line)) is not None
    }
    if not allocas:
        raise RuntimeError(f"{case}: worker declares no alloca")
    for index in range(start + 1, end):
        load = re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*load\b[^\n]*,\s*ptr\s+(%[-A-Za-z$._0-9]+)", lines[index])
        if load is None or load.group(2) not in allocas:
            continue
        lines.insert(index + 1, lines[index].replace(load.group(1), "%999", 1))
        ir_path.write_text("".join(lines))
        return
    raise RuntimeError(f"{case}: no load through the local alloca")


def _one_store_load_field(gate, body: str) -> str:
    access = gate.field_access(body)
    candidates = [field for field, (stores, loads) in access.items() if len(stores) == 1 and len(loads) == 1]
    if not candidates:
        raise RuntimeError("the fixture no longer has a one-store, one-load slot")
    return candidates[0]


# register-value-load

@case
def register_value_load(ctx: Fixtures):
    root = _copy_run(ctx, "register-value-load")
    _drop_event(_first_log(root, "register-value-load:"), "register-value-load:")
    return ExpectRed("stopped taking a slot",
                     ctx.gate("check-register-value-load.py", root))


@case
def register_value_load_ir(ctx: Fixtures):
    root = _copy_run(ctx, "register-value-load")
    gate = _load_gate(ctx, "check-register-value-load.py", "register_gate")
    case_name = "zfn-register-value-load-body-first"
    for ir_path in sorted(root.glob("t_*.pre.ll")):
        lines = ir_path.read_text(errors="replace").splitlines(True)
        body = gate.function_body("".join(lines), f"{case_name}.worker")
        if body is None:
            continue
        field = _one_store_load_field(gate, body)
        _, index = gate.field_access(body)[field][1][0]
        target = _worker_start(lines, case_name) + index
        lines.insert(target + 1, lines[target])
        ir_path.write_text("".join(lines))
        break
    else:
        raise RuntimeError("missing the body-first pin's module")
    return ExpectRed("the count line and the body disagree",
                     ctx.gate("check-register-value-load.py", root))


@case
def register_value_load_cleanup(ctx: Fixtures):
    root = _copy_run(ctx, "register-value-load")
    gate = _load_gate(ctx, "check-register-value-load.py", "register_gate_cleanup")
    case_name = "cancel-cleanup-spill-arm-reads"
    ir_path = root / f"t_{case_name}.pre.ll"
    ir = ir_path.read_text(errors="replace")
    lines = ir.splitlines(True)
    start = _worker_start(lines, case_name)
    body = gate.function_body(ir, f"{case_name}.worker")
    body_lines = body.splitlines()
    inside = set()
    for target in gate.cancel_guard_targets(body):
        inside |= gate.reachable_blocks(body_lines, target)
    if not inside:
        raise RuntimeError("the cleanup pin has no cancel guard target")
    access = gate.field_access(body)
    candidates = {field: entry for field, entry in access.items() if len(entry[0]) == 1}
    if len(candidates) != 1:
        raise RuntimeError(f"the cleanup pin has {len(candidates)} spill slot(s)")
    field, (_, loads) = next(iter(candidates.items()))
    found = [(result, index) for result, index in loads if gate.block_of_line(body_lines, index) in inside]
    if len(found) != 1:
        raise RuntimeError(f"field {field} carries {len(found)} loads in the cleanup")
    result, index = found[0]
    pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
    consumers = [at for at, line in enumerate(body_lines) if pattern.search(line) and at != index]
    if not consumers:
        raise RuntimeError(f"{result} is read by nothing")
    load_text = lines[start + index]
    del lines[start + index]
    lines.insert(start + consumers[0] - 1, load_text)
    ir_path.write_text("".join(lines))
    return ExpectRed("not at the cleanup entry", ctx.gate("check-register-value-load.py", root))


@case
def register_value_load_branch(ctx: Fixtures):
    root = _copy_run(ctx, "register-value-load")
    _replace_log(root / "t_zfn-register-value-load-branch-merge.c.log",
                 "anchor_kind=branch", "anchor_kind=body_first")
    return ExpectRed("anchor_kind=body_first, expected one of",
                     ctx.gate("check-register-value-load.py", root))


# resume-value-load

@case
def resume_value_load(ctx: Fixtures):
    root = _copy_run(ctx, "resume-value-load")
    _drop_event(_first_log(root, "resume-value-load:"), "resume-value-load:")
    return ExpectRed("stopped being counted", ctx.gate("check-resume-value-load.py", root))


@case
def resume_value_load_ir(ctx: Fixtures):
    root = _copy_run(ctx, "resume-value-load")
    gate = _load_gate(ctx, "check-resume-value-load.py", "resume_gate")
    case_name = "zfn-resume-value-load-direct-same-segment"
    for ir_path in sorted(root.glob("t_*.pre.ll")):
        lines = ir_path.read_text(errors="replace").splitlines(True)
        body = gate.function_body("".join(lines), f"{case_name}.worker")
        if body is None:
            continue
        pointers = gate.payload_pointers(body)
        if len(pointers) != 1:
            raise RuntimeError("the fixture no longer has one payload pointer")
        start = _worker_start(lines, case_name)
        for index, line in enumerate(body.splitlines(True)):
            fact = gate.LOAD.match(line)
            if fact is None or fact.group(3) not in pointers:
                continue
            lines.insert(start + index + 1, line)
            ir_path.write_text("".join(lines))
            break
        else:
            raise RuntimeError("the fixture no longer loads the payload")
        break
    else:
        raise RuntimeError("missing the same-segment pin's module")
    return ExpectRed("the count line and the body disagree", ctx.gate("check-resume-value-load.py", root))


@case
def resume_value_load_frame(ctx: Fixtures):
    root = _copy_run(ctx, "resume-value-load")
    _drop_event(root / "t_zfn-resume-value-load-frame-body-first.c.log", "resume-value-load:")
    return ExpectRed("stopped taking a slot", ctx.gate("check-resume-value-load.py", root))


@case
def resume_value_load_frame_ir(ctx: Fixtures):
    root = _copy_run(ctx, "resume-value-load")
    gate = _load_gate(ctx, "check-resume-value-load.py", "resume_frame_gate")
    case_name = "zfn-resume-value-load-frame-body-first"
    for ir_path in sorted(root.glob("t_*.pre.ll")):
        lines = ir_path.read_text(errors="replace").splitlines(True)
        body = gate.function_body("".join(lines), f"{case_name}.worker")
        if body is None:
            continue
        field = _one_store_load_field(gate, body)
        _, index = gate.field_access(body)[field][1][0]
        target = _worker_start(lines, case_name) + index
        lines.insert(target + 1, lines[target])
        ir_path.write_text("".join(lines))
        break
    else:
        raise RuntimeError("missing the frame body-first pin's module")
    return ExpectRed("the count line and the body disagree", ctx.gate("check-resume-value-load.py", root))


@case
def resume_value_load_delivery(ctx: Fixtures):
    root = _copy_run(ctx, "resume-value-load")
    _replace_log(root / "t_zfn-resume-value-load-direct-switch.c.log",
                 "anchor_kind=delivery", "anchor_kind=cycle_container")
    return ExpectRed("anchor_kind=cycle_container, expected one of",
                     ctx.gate("check-resume-value-load.py", root))


# call-result-load

@case
def call_result_load(ctx: Fixtures):
    root = _copy_run(ctx, "call-result-load")
    _drop_event(_first_log(root, "call-result-load:"), "call-result-load:")
    return ExpectRed("stopped being counted", ctx.gate("check-call-result-load.py", root))


@case
def call_result_load_ir(ctx: Fixtures):
    root = _copy_run(ctx, "call-result-load")
    gate = _load_gate(ctx, "check-call-result-load.py", "call_result_gate")
    case_name = "zfn-call-result-load-same-segment"
    for ir_path in sorted(root.glob("t_*.pre.ll")):
        lines = ir_path.read_text(errors="replace").splitlines(True)
        body = gate.function_body("".join(lines), f"{case_name}.worker")
        if body is None:
            continue
        storage = gate.result_storage(body, case_name)
        keys = gate.storage_keys(body)
        start = _worker_start(lines, case_name)
        for index, line in enumerate(body.splitlines(True)):
            fact = gate.LOAD.match(line)
            if fact is None or keys.get(fact.group(3), fact.group(3)) != storage:
                continue
            lines.insert(start + index + 1, line)
            ir_path.write_text("".join(lines))
            break
        else:
            raise RuntimeError("the fixture no longer loads the call result")
        break
    else:
        raise RuntimeError("missing the same-segment pin's module")
    return ExpectRed("the count line and the body disagree", ctx.gate("check-call-result-load.py", root))


@case
def call_result_load_cleanup(ctx: Fixtures):
    root = _copy_run(ctx, "call-result-load")
    gate = _load_gate(ctx, "check-call-result-load.py", "call_result_cleanup_gate")
    case_name = "cancel-cleanup-call-result-inner-loop"
    ir_path = root / f"t_{case_name}.pre.ll"
    ir = ir_path.read_text(errors="replace")
    lines = ir.splitlines(True)
    start = _worker_start(lines, case_name)
    body = gate.function_body(ir, f"{case_name}.worker")
    body_lines = body.splitlines()
    inside = set()
    for target in gate.cancel_guard_targets(body):
        inside |= gate.reachable_blocks(body_lines, target)
    if not inside:
        raise RuntimeError("the cleanup pin has no cancel guard target")
    storage = gate.result_storage(body, case_name)
    keys = gate.storage_keys(body)
    found = [
        (fact.group(1), index) for index, line in enumerate(body_lines)
        if (fact := gate.LOAD.match(line)) is not None
        and keys.get(fact.group(3), fact.group(3)) == storage
        and gate.block_of_line(body_lines, index) in inside
    ]
    if len(found) != 1:
        raise RuntimeError(f"the cleanup carries {len(found)} result load(s)")
    result, index = found[0]
    pattern = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
    consumers = [at for at, line in enumerate(body_lines) if pattern.search(line) and at != index]
    if not consumers:
        raise RuntimeError(f"{result} is read by nothing")
    load_text = lines[start + index]
    del lines[start + index]
    lines.insert(start + consumers[0] - 1, load_text)
    ir_path.write_text("".join(lines))
    return ExpectRed("not at the cleanup entry", ctx.gate("check-call-result-load.py", root))


@case
def call_result_load_delivery(ctx: Fixtures):
    root = _copy_run(ctx, "call-result-load")
    _replace_log(root / "t_zfn-call-result-load-labeled-block-break.c.log",
                 "anchor_kind=delivery", "anchor_kind=cycle_container")
    return ExpectRed("anchor_kind=cycle_container, expected delivery",
                     ctx.gate("check-call-result-load.py", root))


@case
def call_result_load_branch(ctx: Fixtures):
    root = _copy_run(ctx, "call-result-load")
    path = root / "t_zfn-call-result-load-two-loops-skippable.c.log"
    lines = path.read_text(errors="replace").splitlines(True)
    for index, line in enumerate(lines):
        if "call-result-load:" in line and "anchor_kind=branch" in line:
            lines[index] = line.replace("anchor_kind=branch", "anchor_kind=cycle_container", 1)
            break
    else:
        raise RuntimeError(f"{path}: the call-result branch anchor is gone")
    path.write_text("".join(lines))
    return ExpectRed("anchor_kind=cycle_container, expected branch",
                     ctx.gate("check-call-result-load.py", root))


# param-load

@case
def param_load_pair(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    log = root / "t_zfn-param-loop-after-zcall.c.log"
    text = log.read_text(errors="replace")
    containers = {int(match.group(1)) for match in re.finditer(r"param-load: .*? anchor=(\d+) anchor_kind=cycle_container", text)}
    if not containers:
        raise RuntimeError("the pair pin no longer logs a cycle container")
    moved = max(containers) + 100
    log.write_text(re.sub(r"(param-load: .*? anchor=)\d+( anchor_kind=cycle_container)",
                          lambda match: f"{match.group(1)}{moved}{match.group(2)}", text))
    return ExpectRed("preheader names container 1[0-9]{2} while the call result reads back from",
                     ctx.gate("check-param-load.py", root))


@case
def param_load_reason(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    _replace_log(root / "t_zfn-param-loop-switch-zcall.c.log",
                 "reason=admissible", "reason=root-not-before")
    return ExpectRed("reason=root-not-before, expected admissible", ctx.gate("check-param-load.py", root))


@case
def param_load_two_loops(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    _replace_log(root / "t_zfn-param-two-loops.c.log", "readers=2 loads=1", "readers=2 loads=2")
    return ExpectRed("loads=2, expected 1", ctx.gate("check-param-load.py", root))


@case
def param_load_branch(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    _replace_log(root / "t_zfn-param-branch-merge.c.log",
                 "anchor_kind=branch readers=2 loads=1", "anchor_kind=branch readers=2 loads=2")
    return ExpectRed("loads=2, expected 1", ctx.gate("check-param-load.py", root))


@case
def param_load_two_loops_branch(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    _replace_log(root / "t_zfn-param-two-loops-skippable.c.log",
                 "anchor_kind=branch", "anchor_kind=cycle_container")
    return ExpectRed("anchor_kind=cycle_container, expected branch", ctx.gate("check-param-load.py", root))


@case
def param_load_cleanup_body(ctx: Fixtures):
    root = _copy_run(ctx, "param-load")
    log = root / "t_zfn-param-cleanup-outside.c.log"
    lines = log.read_text(errors="replace").splitlines(True)
    for index, line in enumerate(lines):
        if "param-load:" in line and "body_id=0 " not in line:
            lines[index] = line.replace("anchor_kind=def_reader", "anchor_kind=cleanup_entry", 1)
            break
    else:
        raise RuntimeError(f"{log}: no cleanup-body param-load row")
    log.write_text("".join(lines))
    return ExpectRed("cleanup row kind cleanup_entry is not the covering body anchor",
                     ctx.gate("check-param-load.py", root))


# value-container-load and alloc-load

@case
def value_container_load_ir(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    _duplicate_local_load(root / "t_zfn-value-container-two-reads.pre.ll", "zfn-value-container-two-reads")
    return ExpectRed("carries 2 loads", ctx.gate("check-value-container-load.py", root))


@case
def value_container_load_ir_frame(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    facts = _load_ir_facts(ctx)
    case_name = "zfn-value-container-frame-two-reads"
    ir_path = root / f"t_{case_name}.pre.ll"
    text = ir_path.read_text(errors="replace")
    body = facts.function_body(text, f"{case_name}.worker")
    if body is None:
        raise RuntimeError("missing the frame pin's worker body")
    fields = facts.field_access(body)
    containers = [field for field, (stores, _) in fields.items() if len(stores) >= 2]
    if len(containers) != 1:
        raise RuntimeError(f"expected one multi-delivery frame field, found {sorted(containers)}")
    slot_pointers = {result for result, index in facts.frame_fields(body)[1].items() if index == containers[0]}
    lines = text.splitlines(True)
    body_line = text[:text.index(body)].count("\n")
    for index in range(body_line, len(lines)):
        load = facts.LOAD.match(lines[index])
        if load is None or load.group(2) not in slot_pointers:
            continue
        lines.insert(index + 1, lines[index].replace(load.group(1), "%999", 1))
        ir_path.write_text("".join(lines))
        break
    else:
        raise RuntimeError("the frame pin no longer loads through the container field")
    return ExpectRed("frame field [0-9]+ carries 2 loads", ctx.gate("check-value-container-load.py", root))


@case
def value_container_load_preheader(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    _replace_log(
        root / "t_zfn-value-container-loop.c.log",
        "anchor_kind=cycle_container",
        "anchor_kind=body_first",
    )
    return ExpectRed(
        "anchor_kind=body_first, expected cycle_container",
        ctx.gate("check-value-container-load.py", root),
    )


@case
def value_container_load_branch_refusal(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    path = root / "t_zfn-value-container-sibling-arms.c.log"
    lines = path.read_text(errors="replace").splitlines(True)
    for index, line in enumerate(lines):
        if "value-container-load:" not in line:
            continue
        if "anchor_kind=def_reader" not in line:
            raise RuntimeError(f"{path}: the value-container event no longer reports def_reader")
        lines[index] = line.replace("anchor_kind=def_reader", "anchor_kind=branch")
        path.write_text("".join(lines))
        break
    else:
        raise RuntimeError(f"{path}: no value-container-load event")
    return ExpectRed(
        "anchor_kind=branch, expected def_reader",
        ctx.gate("check-value-container-load.py", root),
    )


@case
def value_container_load_cleanup(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    facts = _load_ir_facts(ctx)
    case_name = "cancel-cleanup-value-container-two-reads"
    ir_path = root / f"t_{case_name}.pre.ll"
    text = ir_path.read_text(errors="replace")
    body = facts.function_body(text, f"{case_name}.worker")
    if body is None:
        raise RuntimeError("missing the cleanup pin's worker body")
    targets = facts.cancel_guard_targets(body)
    if not targets:
        raise RuntimeError("the cleanup pin has no cancel guard target")
    fields = facts.field_access(body)
    containers = [field for field, (stores, _) in fields.items() if len(stores) >= 2]
    if len(containers) != 1:
        raise RuntimeError(f"expected one multi-delivery frame field, found {sorted(containers)}")
    slot_pointers = {result for result, index in facts.frame_fields(body)[1].items() if index == containers[0]}
    lines = text.splitlines(True)
    body_line = text[:text.index(body)].count("\n")
    labels = {f"{target}:" for target in targets}
    for index in range(body_line, len(lines)):
        if lines[index].strip() not in labels:
            continue
        for cursor in range(index + 1, len(lines)):
            if lines[cursor].strip().endswith(":"):
                break
            load = facts.LOAD.match(lines[cursor])
            if load is None or load.group(2) not in slot_pointers:
                continue
            lines.insert(cursor + 1, lines[cursor])
            ir_path.write_text("".join(lines))
            break
        else:
            continue
        break
    else:
        raise RuntimeError("the cleanup target block no longer holds the container load")
    return ExpectRed("the cleanup subtree carries 2 container loads",
                     ctx.gate("check-value-container-load.py", root))


@case
def value_container_load_cleanup_refused(ctx: Fixtures):
    root = _copy_run(ctx, "value-container-load")
    facts = _load_ir_facts(ctx)
    case_name = "cancel-cleanup-value-container-inner-delivery"
    ir_path = root / f"t_{case_name}.pre.ll"
    text = ir_path.read_text(errors="replace")
    body = facts.function_body(text, f"{case_name}.worker")
    if body is None:
        raise RuntimeError("missing the inner-delivery pin's worker body")
    targets = facts.cancel_guard_targets(body)
    if not targets:
        raise RuntimeError("the inner-delivery pin has no cancel guard target")
    allocas = set(re.findall(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", body, re.MULTILINE))
    lines = text.splitlines(True)
    body_line = text[:text.index(body)].count("\n")
    labels = {f"{target}:" for target in targets}
    for index in range(body_line, len(lines)):
        load = facts.LOAD.match(lines[index])
        if load is None or load.group(2) not in allocas:
            continue
        moved = lines.pop(index)
        target_line = next((at for at in range(body_line, len(lines)) if lines[at].strip() in labels), None)
        if target_line is None:
            raise RuntimeError("the cancel target block disappeared while moving the arm load")
        lines.insert(target_line + 1, moved)
        ir_path.write_text("".join(lines))
        break
    else:
        raise RuntimeError("the inner-delivery pin no longer loads through an alloca")
    return ExpectRed("stands at the cleanup entry", ctx.gate("check-value-container-load.py", root))


@case
def alloc_load_ir(ctx: Fixtures):
    root = _copy_run(ctx, "alloc-load")
    _duplicate_local_load(root / "t_alloc-two-reads-same-segment.pre.ll", "alloc-two-reads-same-segment")
    return ExpectRed("carries 2 loads", ctx.gate("check-alloc-load.py", root))


@case
def alloc_load_preheader(ctx: Fixtures):
    root = _copy_run(ctx, "alloc-load")
    path = root / "t_alloc-two-reads-store-before-loop.pre.ll"
    lines = path.read_text(errors="replace").splitlines(True)
    start = _worker_start(lines, "alloc-two-reads-store-before-loop")
    end = next((index for index in range(start + 1, len(lines)) if lines[index] == "}\n"), None)
    if end is None:
        raise RuntimeError("alloc-two-reads-store-before-loop: worker body never closes")
    allocas = {
        match.group(1) for line in lines[start + 1:end]
        if (match := re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*alloca\b", line)) is not None
    }
    stores: dict[str, int] = {}
    loads: dict[str, list[tuple[int, str]]] = {}
    for index in range(start + 1, end):
        store = re.match(r"^\s*store\b[^\n]*,\s*ptr\s+(%[-A-Za-z$._0-9]+)", lines[index])
        if store is not None and store.group(1) in allocas:
            stores[store.group(1)] = stores.get(store.group(1), 0) + 1
            continue
        load = re.match(r"^\s*(%[-A-Za-z$._0-9]+)\s*=\s*load\b[^\n]*,\s*ptr\s+(%[-A-Za-z$._0-9]+)", lines[index])
        if load is not None and load.group(2) in allocas:
            loads.setdefault(load.group(2), []).append((index, load.group(1)))
    target = next(
        (name for name in allocas if stores.get(name) == 1 and len(loads.get(name, [])) == 1),
        None,
    )
    if target is None:
        raise RuntimeError("the preheader pin no longer has a one-store, one-load local")
    load_index, result = loads[target][0]
    use_index = next(
        (index for index in range(load_index + 1, end) if result in lines[index]),
        None,
    )
    if use_index is None:
        raise RuntimeError("the preheader load is read by nothing")
    moved = lines.pop(load_index)
    lines.insert(use_index, moved)
    path.write_text("".join(lines))
    return ExpectRed("which is not a loop preheader", ctx.gate("check-alloc-load.py", root))
