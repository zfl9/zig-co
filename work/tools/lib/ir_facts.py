"""Facts about a pre-optimization LLVM module, read as line text.

Three gates read the module the engine leaves behind (`ZIG_CO_IR=pre`) because the lowering passes
they pin have no runtime observable: a load count, an alloca's readers, a folded switch's shape.
Each one used to carry its own copy of "which line is a load of which value", and a regex fixed in
one copy does not fix the others. The rules live here, stated once:

- a definition and the line it defines are matched by `LOAD`, `STORE` and `ALLOCA`;
- the pointer operand is the one after the comma (`load i32, ptr %p`, `store i32 %v, ptr %p`).
  A pointee type may itself contain `ptr` (`load ptr, ptr %p`), so the first `ptr` on the line is
  the type half the time and the operand the other;
- `function_body` takes a symbol's body out of the module by its `define` line and the first
  `}` at column zero, and `load_use_count` counts the instructions that name a load's result;
- `frame_fields` and `field_access` answer where a zfn's frame is and what each field carries: the
  frame is the base of the `i8` load the entry dispatch switches on, and a field's stores and loads
  are the accesses through any `getelementptr` of it. The program-counter field is excluded by the
  caller, because every yield and call rewrites it.

Limits of a line reader, not of the compiler: a trailing `;` comment is not stripped (the engine's
modules print comments on their own lines), and a `%name` inside a string constant would be counted
(no such constant carries one today). Anything structural about `*.zig` source goes through
`source-ast/`; this module is only for the IR the pass emits.
"""

import re
import sys

VALUE = r"%[-A-Za-z$._0-9]+"
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
ALLOCA = re.compile(r"^\s*(" + VALUE + r")\s*=\s*alloca\b")
# Both forms anchor on the comma before the operand: `load <ty>, ptr %p` and `store <ty> <v>, ptr %p`.
LOAD = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load\b[^\n]*,\s*ptr\s+(" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*,\s*ptr\s+(" + VALUE + r")")
# The frame layout is read through constant-index GEPs of the frame parameter: `i32 0, i32 N`. The
# optional tail is metadata (`!dbg`, `!tbaa`): a delivery pointer is built at the source `br`, so it
# carries the location the entry-zone pointers do not.
GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds (.*?), ptr (" + VALUE + r"), i32 0, i32 (\d+)(?:, !.*)?$"
)
TYPED_LOAD = re.compile(r"^\s*(" + VALUE + r")\s*=\s*load ([^,\n]+),\s*ptr\s+(" + VALUE + r")")
SWITCH_I8 = re.compile(r"^\s*switch i8 (" + VALUE + r"),")


def function_body(ir: str, symbol: str) -> str | None:
    """The body of `symbol` in `ir`, or None when no `define` line names it.

    A `define` without a closing `}` is the module being truncated, not a missing symbol: the caller
    is reading evidence, so this aborts the read instead of answering absence.
    """
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        raise ValueError(f"the body of {symbol} never closes: the module is truncated")
    return ir[match.end():end]


def name_pattern(name: str) -> str:
    """A regex matching one SSA name exactly (identifier characters bound both sides)."""
    return r"(?<![-A-Za-z$._0-9])" + re.escape(name) + r"(?![-A-Za-z$._0-9])"


def load_use_count(body: str, load_line: str) -> int:
    """How many instructions name the value this load defines (the load's own line excluded)."""
    result = load_line.split("=", 1)[0].strip()
    if not result.startswith("%"):
        return 0
    pattern = name_pattern(result)
    stripped = load_line.strip()
    return sum(1 for line in body.splitlines() if re.search(pattern, line) and line.strip() != stripped)


def frame_fields(body: str) -> tuple[int, dict[str, int]]:
    """The frame's program-counter field index and its slot-pointer values by GEP result.

    The frame is the struct parameter whose program-counter field is loaded as `i8` and switched on:
    that pair is the entry dispatch, and it is the one access every zfn body starts with. Anchoring
    the derivation on the dispatch keeps the search from picking the task head, whose fields are also
    constant-index GEPs of a parameter. The dispatch field is returned separately: it is stored once
    (the yield parks the task) and loaded once (the dispatch), which is the same shape a spilled
    value's slot has, so the caller has to exclude it by identity rather than by shape.
    """
    gepts: dict[str, tuple[str, int]] = {}
    for line in body.splitlines():
        fact = GEP.match(line)
        if fact is not None:
            gepts[fact.group(1)] = (fact.group(3), int(fact.group(4)))
    dispatched: dict[str, str] = {}
    for line in body.splitlines():
        fact = TYPED_LOAD.match(line)
        if fact is not None and fact.group(2).strip() == "i8":
            dispatched[fact.group(1)] = fact.group(3)
    frame = None
    pc_field = 0
    for line in body.splitlines():
        switched = SWITCH_I8.match(line)
        if switched is None:
            continue
        pointer = dispatched.get(switched.group(1))
        if pointer is None:
            continue
        owner = gepts.get(pointer)
        if owner is None:
            continue
        frame, pc_field = owner
        break
    if frame is None:
        sys.exit("no entry dispatch found: the frame's program-counter field could not be located")
    return pc_field, {result: index for result, (base, index) in gepts.items() if base == frame}


def field_access(body: str) -> dict[int, tuple[list[int], list[tuple[str, int]]]]:
    """Per frame field: the store line indexes, and the (result, line index) of every load.

    The program-counter field is dropped: it is written by every yield and every call and read by the
    entry dispatch, so it shares the spilled value's one-store-one-load shape in a body with exactly
    one suspension.
    """
    pc_field, fields = frame_fields(body)
    stores: dict[int, list[int]] = {}
    loads: dict[int, list[tuple[str, int]]] = {}
    for index, line in enumerate(body.splitlines()):
        store = STORE.match(line)
        if store is not None and store.group(1) in fields:
            stores.setdefault(fields[store.group(1)], []).append(index)
        load = LOAD.match(line)
        if load is not None and load.group(2) in fields:
            loads.setdefault(fields[load.group(2)], []).append((load.group(1), index))
    return {
        field: (stores.get(field, []), loads.get(field, []))
        for field in set(stores) | set(loads)
        if field != pc_field
    }


def load_result_is_read(body: str, load_line: str) -> bool:
    """Whether some other instruction in the body names the value this load defines.

    Existence in the right block says where the load stands, not that anyone reads it: a reader
    whose operand an earlier rewrite already replaced leaves its own load dead, and a dead load is
    exactly what a placement that did not happen looks like.
    """
    return load_use_count(body, load_line) > 0


# The cancel guard: a field pointer into the Task type, loaded as `i1`, then branched with the
# canceling prong first. The true target is the cleanup body the guard enters.
TASK_GEP = re.compile(
    r'^\s*(' + VALUE + r') = getelementptr inbounds %"ztask\.Task\([^"]*\)", ptr ' + VALUE + r", i32 0, i32 \d+"
)
CANCEL_LOAD = re.compile(r"^\s*(" + VALUE + r") = load i1, ptr (" + VALUE + r")")
CANCEL_BRANCH = re.compile(
    r"^\s*br i1 (" + VALUE + r"), label %([A-Za-z_][-A-Za-z0-9_.$]*), label %"
)
BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def cancel_guard_targets(body: str) -> set[str]:
    """The blocks a cancel guard branches to when `task.canceling` is set.

    A cleanup body is entered by the cancel arm, which is not a drive: the guard reads the task's
    canceling flag and branches into the cleanup clone first. That branch is the only IR evidence
    that a block belongs to the cleanup rather than to the ordinary path the same defer also runs
    on, so a gate pinning a cleanup placement locates the body through it.
    """
    task_geps: set[str] = set()
    cancel_loads: set[str] = set()
    targets: set[str] = set()
    for line in body.splitlines():
        gep = TASK_GEP.match(line)
        if gep is not None:
            task_geps.add(gep.group(1))
    for line in body.splitlines():
        load = CANCEL_LOAD.match(line)
        if load is not None and load.group(2) in task_geps:
            cancel_loads.add(load.group(1))
    for line in body.splitlines():
        branch = CANCEL_BRANCH.match(line)
        if branch is not None and branch.group(1) in cancel_loads:
            targets.add(branch.group(2))
    return targets


def reachable_blocks(lines: list[str], start: str) -> set[str]:
    """Every block reachable from `start` by following branches, `start` included.

    A cleanup body is a subtree of the function's own blocks (it is spliced in, not outlined), so
    "inside the cleanup" is the reachable set of its guard target. Following only branch operands
    keeps the walk away from a block that shares a successor with the cleanup: nothing outside the
    guard's target is reachable from it unless a branch leads there.
    """
    starts: dict[str, int] = {}
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            starts[label.group(1)] = index
    if start not in starts:
        sys.exit(f"no block named {start}: the cancel guard names a label the body does not have")
    order = list(starts.items())
    bounds: dict[str, tuple[int, int]] = {}
    for position, (name, at) in enumerate(order):
        end = order[position + 1][1] if position + 1 < len(order) else len(lines)
        bounds[name] = (at, end)
    seen: set[str] = set()
    pending = [start]
    while pending:
        current = pending.pop()
        if current in seen:
            continue
        seen.add(current)
        span = bounds.get(current)
        if span is None:
            continue
        for line in lines[span[0]:span[1]]:
            for target in BRANCH_TARGET.findall(line):
                if target in bounds and target not in seen:
                    pending.append(target)
    return seen
