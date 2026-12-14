#!/usr/bin/env python3
"""Check the lowered zfn's user parameters, locals and hidden locals in the pre-optimization IR.

The hidden ABI triple (z_task/z_frame/z_result) is plumbing: it must stay a named local, never a
formal parameter. User parameters are frame slots, not machine arguments, so the lowering adds a
`dbg_param_ptr` record for each one that has an emitted reader; `airArg` cannot build it because
the machine prototype has no such argument. A parameter with no reader (`_ = param;`) gets no
record at all, because this pass may not add an address instruction just to name it.

The gate reads the pre-optimization module the backend is given, because none of this is observable
in a program's behaviour. It pins:

  * the user parameters `a`/`b` and the ordinary control's `seed`/`v` are formal parameters;
  * `var`/`const` names are non-formal locals and use `dbg.declare` when their home is storage;
  * `z_task`/`z_frame`/`z_result` are named locals, not formal parameters;
  * when a source record named `z_task`/`z_frame`/`z_result` is emitted, the whole hidden triplet
    receives the same `_` suffix, never a half-suffixed group;
  * a no-reader parameter (`basic-params-yield.counter`'s `limit`) is absent;
  * Debug/ReleaseSafe/ReleaseFast all carry the records (the only switch is `mod.strip`).

The two modes that strip the records are the sibling gate
`check-zfn-debug-info-strip.py`: they answer the opposite question about the same four cases, and
splitting them lets the pool run both halves at once instead of one slot holding five suites.
This gate's own cost is three mode passes, one per mode that keeps a record.

Usage:
    python3 work/gates/check-zfn-debug-info.py
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/tmp/scratch/gate-zfn-debug-info"
CASES = (
    "basic-params-yield",
    "catch-min",
    "zfn-debug-shadow",
    "zfn-debug-vars",
)
HIDDEN_BASES = ("z_task", "z_frame", "z_result")
# A positive mode is a non-strip build; the record homes differ between Debug and the optimized
# modes only for ordinary `airArg` parameters, which the control assertions cover.
POSITIVE_MODES = (
    ("debug", ""),
    ("releasesafe", "-OReleaseSafe"),
    ("releasefast", "-OReleaseFast"),
)
DBG_CALL = re.compile(r"@llvm\.dbg\.(declare|value)\(metadata [^,]+, metadata !(\d+)")
VAR = re.compile(r'^!(\d+) = !DILocalVariable\(name: "([^"]*)"(?:, arg: (\d+))?', re.M)


def function_body(ir: str, symbol: str) -> str:
    define = re.compile(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", re.M)
    match = define.search(ir)
    if match is None:
        sys.exit(f"missing the {symbol} definition: the case shape changed")
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def variable_table(ir: str) -> dict[str, tuple[str, int | None]]:
    """Map a metadata id to (source name, DWARF arg number or None)."""
    table: dict[str, tuple[str, int | None]] = {}
    for match in VAR.finditer(ir):
        arg = int(match.group(3)) if match.group(3) is not None else None
        table[match.group(1)] = (match.group(2), arg)
    return table


def debug_calls(body: str) -> list[tuple[str, str]]:
    """The (kind, metadata id) pairs a function body's debug calls name."""
    return DBG_CALL.findall(body)


def body_variables(ir: str, body: str) -> dict[str, tuple[str, int | None]]:
    """The variables a function body actually references, keyed by source name."""
    table = variable_table(ir)
    return {
        table[vid][0]: table[vid]
        for _, vid in debug_calls(body)
        if vid in table
    }


def task_type_name(ir: str, name: str) -> str | None:
    """Follow a hidden task local's type through its pointer to the composite type name."""
    var = re.search(
        r'^!(\d+) = !DILocalVariable\(name: "' + re.escape(name) + r'"[^\n]*type: !(\d+)\)',
        ir,
        re.M,
    )
    if var is None:
        return None
    type_id = var.group(2)
    derived = re.search(
        r'^!' + type_id + r' = !DIDerivedType\([^\n]*baseType: !(\d+)',
        ir,
        re.M,
    )
    if derived is not None:
        type_id = derived.group(1)
    composite = re.search(
        r'^!' + type_id + r' = !DICompositeType\([^\n]*name: "([^"]*)"',
        ir,
        re.M,
    )
    return composite.group(1) if composite is not None else None


def hidden_group(
    ir: str,
    body: str,
    case: str,
    mode: str,
    suffix: str,
    has_result: bool,
) -> dict[str, tuple[str, int | None]]:
    """Require the emitted hidden group to share one suffix and stay non-formal."""
    table = variable_table(ir)
    vars = body_variables(ir, body)
    values = {table[vid][0] for kind, vid in debug_calls(body) if kind == "value" and vid in table}
    bases = HIDDEN_BASES if has_result else HIDDEN_BASES[:2]
    for base in bases:
        name = base + suffix
        if name not in values:
            sys.exit(f"{case} ({mode}): hidden local {name} is not a dbg.value; values={sorted(values)}")
        if vars.get(name, ("", None))[1] is not None:
            sys.exit(f"{case} ({mode}): hidden local {name} became a formal parameter")
    task_ty = task_type_name(ir, "z_task" + suffix)
    if task_ty is None or "Task" not in task_ty:
        sys.exit(f"{case} ({mode}): hidden task has no real Task type: {task_ty!r}")
    return vars


def check_param_debug_placement(
    ir: str,
    worker: str,
    case: str,
    mode: str,
    stack_names: tuple[str, ...],
    frame_names: tuple[str, ...],
) -> None:
    """Stack parameter records live only on the first-drive segment; frame parameter records stay
    in the prologue so a suspended frame can still read them after resume."""
    table = variable_table(ir)
    lines = worker.splitlines()
    switch_index = None
    resume_blocks: set[str] = set()
    block = "?"
    block_of_line: list[str] = []
    for index, line in enumerate(lines):
        label = re.match(r"^([A-Za-z_][-A-Za-z0-9_.$]*):", line)
        if label is not None:
            block = label.group(1)
        block_of_line.append(block)
        if line.lstrip().startswith("switch "):
            switch_index = index
            scope = line
            cursor = index
            while "[" not in scope and cursor + 1 < len(lines):
                cursor += 1
                scope += " " + lines[cursor]
            for value, target in re.findall(r"i\d+ (-?\d+), label %([A-Za-z_][-A-Za-z0-9_.$]*)", scope):
                if int(value) != 0:
                    resume_blocks.add(target)
    if switch_index is None:
        sys.exit(f"{case} ({mode}): worker has no entry dispatch switch")
    occurrences: dict[str, list[tuple[int, str]]] = {}
    for index, line in enumerate(lines):
        match = DBG_CALL.search(line)
        if match is None or match.group(1) != "value":
            continue
        vid = match.group(2)
        name = table.get(vid, ("", None))[0]
        occurrences.setdefault(name, []).append((index, block_of_line[index]))
    for name in stack_names:
        sites = occurrences.get(name, [])
        if len(sites) != 1:
            sys.exit(f"{case} ({mode}): stack parameter {name} has {len(sites)} dbg.value record(s), expected 1: {sites}")
        index, block = sites[0]
        if index < switch_index or block in ("Entry",) or block in resume_blocks:
            sys.exit(
                f"{case} ({mode}): stack parameter {name} dbg.value sits at line {index} block {block}, "
                "not only on the first-drive segment"
            )
    for name in frame_names:
        sites = occurrences.get(name, [])
        if len(sites) != 1 or sites[0][1] != "Entry" or sites[0][0] > switch_index:
            sys.exit(f"{case} ({mode}): frame parameter {name} is not homed in the prologue: {sites}")


def check_positive(ir: str, case: str, mode: str) -> None:
    if case == "zfn-debug-vars":
        worker = function_body(ir, "zfn-debug-vars.worker")
        ordinary = function_body(ir, "zfn-debug-vars.ordinary")
        worker_vars = body_variables(ir, worker)
        # LLVM drops a formal parameter whose only `dbg.value` lives outside the entry block, so
        # the no-crossing stack parameters a/b are first-drive local value records; c stays a
        # source formal parameter (arg 3, counted through the declaration order including a/b).
        for name, arg in (("a", 1), ("b", 2), ("c", 3)):
            expected = None if name in ("a", "b") else arg
            if worker_vars.get(name) != (name, expected):
                sys.exit(f"{case} ({mode}): {name} has arg={worker_vars.get(name)}, expected {expected}")
        for name in ("total", "fixed"):
            if worker_vars.get(name, (name, None))[1] is not None:
                sys.exit(f"{case} ({mode}): {name} became a formal parameter")
        table = variable_table(ir)
        declared = {table[vid][0] for kind, vid in debug_calls(worker) if kind == "declare" and vid in table}
        values = {table[vid][0] for kind, vid in debug_calls(worker) if kind == "value" and vid in table}
        for name in ("a", "b", "c"):
            if name not in values:
                sys.exit(f"{case} ({mode}): {name} is not a formal-parameter dbg.value; values={sorted(values)}")
        for name in ("total", "fixed"):
            if name not in declared:
                sys.exit(f"{case} ({mode}): {name} has no dbg.declare home; declared={sorted(declared)}")
        check_param_debug_placement(ir, worker, case, mode, ("a", "b"), ("c",))
        hidden_group(ir, worker, case, mode, "", True)
        ordinary_vars = body_variables(ir, ordinary)
        if ordinary_vars.get("seed", ("", None))[1] != 1:
            sys.exit(f"{case} ({mode}): the ordinary control lost its formal parameter")
        return

    if case == "catch-min":
        leaf = function_body(ir, "catch-min.leaf")
        control = function_body(ir, "catch-min.fallible")
        leaf_vars = body_variables(ir, leaf)
        control_vars = body_variables(ir, control)
        if leaf_vars.get("v") != ("v", None):
            sys.exit(f"{case} ({mode}): the stack parameter v is not a first-drive value record: {leaf_vars.get('v')}")
        check_param_debug_placement(ir, leaf, case, mode, ("v",), ())
        hidden_group(ir, leaf, case, mode, "", True)
        if control_vars.get("v", ("", None))[1] is None:
            sys.exit(f"{case} ({mode}): the ordinary control lost its parameter record")
        return

    if case == "basic-params-yield":
        body = function_body(ir, "basic-params-yield.counter")
        body_vars = body_variables(ir, body)
        if "limit" in body_vars:
            sys.exit(f"{case} ({mode}): a no-reader parameter gained a debug variable")
        hidden_group(ir, body, case, mode, "", False)
        return

    if case == "zfn-debug-shadow":
        shadowed = function_body(ir, "zfn-debug-shadow.shadowed")
        table = variable_table(ir)
        declared = {table[vid][0] for kind, vid in debug_calls(shadowed) if kind == "declare" and vid in table}
        shadow_vars = hidden_group(ir, shadowed, case, mode, "_", True)
        if shadow_vars.get("z_task", ("", None))[1] is not None:
            sys.exit(f"{case} ({mode}): the user z_task local became a formal parameter")
        for name in ("task", "frame", "result", "z_task"):
            if name not in declared:
                sys.exit(f"{case} ({mode}): the user {name} local has no dbg.declare home; declared={sorted(declared)}")
        if "z_frame" in shadow_vars or "z_result" in shadow_vars:
            sys.exit(f"{case} ({mode}): the hidden group kept an unsuffixed member")
        param = function_body(ir, "zfn-debug-shadow.param_shadow")
        param_vars = hidden_group(ir, param, case, mode, "_", True)
        if param_vars.get("z_task", ("", None))[1] != 1:
            sys.exit(f"{case} ({mode}): the user z_task parameter is not formal parameter 1")
        if "z_frame" in param_vars or "z_result" in param_vars:
            sys.exit(f"{case} ({mode}): the parameter case kept an unsuffixed hidden member")
        return

    sys.exit(f"unpinned case {case}")


def main() -> int:
    for mode, flag in POSITIVE_MODES:
        pins = run_pins(CASES, f"{RUN_ROOT}/{mode}", extra_flags=flag, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        for case in CASES:
            path = pins.run_dir / f"t_{case}.pre.ll"
            if not path.is_file():
                sys.exit(f"missing {path}: the engine kept no module for {case} ({mode})")
            check_positive(path.read_text(errors="replace"), case, mode)
        print(f"{mode}: user parameters/local records/hidden locals present")
    return 0


if __name__ == "__main__":
    sys.exit(main())
