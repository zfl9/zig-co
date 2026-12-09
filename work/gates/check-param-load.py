#!/usr/bin/env python3
"""Check where the lowering places a user parameter's frame load.

The prologue used to load every stored parameter before dispatch, so a drive that never reads the
parameter still paid the load. The placement rule now has three outcomes, one per reader context:

  * ordinary readers are grouped by the anchor that dominates them without a suspension: one shared
    field pointer in the prologue and one load at the earliest anchor that reaches its readers (the
    same body, a dominating block, or an ancestor body); a reader-free drive pays nothing. A group
    whose anchor repeats in a drive is moved to its container's preheader when every non-head drive
    root that reaches the container stands at or before it and no suspend point stands between the
    container and the reader. The head reader (`user == container`) is exempt from the root proof:
    its parameter read is the initial store before the head label, and a dispatch jumps to that label
    without re-running the store;
  * a repeating group whose preheader proof fails falls back to one entry load, laid down before the
    entry dispatch: it runs once per drive instead of once per iteration. The refused group records
    the failed proof as the event's `reason` (`root-not-before` or `anchor-crosses-suspend`). Once
    that entry load exists it absorbs every ordinary group -- the load runs on every drive and the
    source proved the slot already holds this drive's value -- so a parameter with a refused
    preheader carries one load however many ordinary groups it had;
  * a cleanup reader runs in a body the cancel arm enters at most once per task. It reuses an entry
    load when one exists. Otherwise the body takes its own load: at the single anchor that covers
    every reader when no reader repeats in a loop the cleanup runs, because the load then runs
    exactly when a reader does and a skipped arm pays nothing; at the cleanup entry when the body
    needs two or more anchors (two arms, or an arm plus a join reader) or contains a repeating
    reader, where one entry load is never above the per-path or per-iteration count. A body or
    preheader load is never reused there: a drive that resumes at a continuation past it reaches
    the cleanup without running it.

The grouping is keyed on the group's anchor, not on its members: a pre-loop reader and a reader
inside the loop share the pre-loop load, because that load already runs once per drive. Only a
group that starts inside the cycle has a frequency to trade.

This gate reads the pre-optimization IR of twenty-five corpus cases. The four original shapes pin one
reader load (`late_done`), the entry load that a resume inside the loop can force (`sparse_read`),
the switch-head preheader (`loop_switch`), and one load per side (`both_mut`). The boundary shapes
pin a dispatch after a yield, a natural loop before the yields, a yield-before-loop continuation-root
preheader, a yield-tail loop, a loop that breaks, a loop with a zcall, seven cleanup cases (owner
outside a loop, a loop inside the cleanup body itself, an owner inside a loop whose reader falls
back to the entry load, a cleanup reader sharing the parameter with a multi-root cycle reader, one
cleanup body reading two parameters, a conditional reader in one arm, and two readers of one
parameter in one cleanup block). Of the seven cleanup cases, `cleanup-loop` and `cleanup-multi-root`
reuse an ordinary entry load and lay nothing on the cancel arm; `cleanup-inner-loop` lays its own
entry row because the reader repeats in a loop the cleanup runs; and the other four ride a body
anchor: `cleanup-outside`, `cleanup-two-params` and `cleanup-two-reads` under the one group that
covers every reader, and `cleanup-conditional` inside the arm so a skipped arm pays nothing. The
`two-reads-one-block` pin covers the body
grouping: two readers of one parameter in one block share one load at the earlier of them, and the
gate requires that load to have more than one use. The `body-before-loop` pin covers the anchor-keyed
rule: a pre-loop reader and a loop reader share the pre-loop load, so the loop adds no second load. A
parameter read in a loop and in a yield-separated second segment pins `one load per side`.

The two non-reader anchors are pinned here as well. `zfn-param-branch-merge` reads the parameter
once inside an `if` arm and once behind the join: the arm body is not single-entry, so its reader
cannot dominate the join read, and the conditional branch in front of both carries one load. A
braced `if` body is a `block` container in AIR and a loop body sits under its `loop`, so the branch
is reached by walking the owner chain through those bodies rather than stopping at the first body
that is not an arm; `zfn-param-two-loops-skippable` pins that climb: the first of two loops stands
behind a braced `if` arm, the forward merge refuses (the first preheader does not dominate the
second loop), and the branch still folds both loop groups into one load. The condition read from
the branch parameter sits in the same block, which is what makes the pin a shared-anchor case
rather than a per-reader fallback.

The last two pins carry the preheader proof itself, because a placement rule that answers a shape
two ways can be right on either side and wrong as a rule. `loop-after-zcall` reads a parameter and a
call result in one loop behind a call: both halves must name the same container, and the gate
compares the parameter's `param-load` anchor with the result's `call-result-load` anchor.
`loop-switch-zcall` reads the parameter as a loop-switch head's operand and puts the call in an arm:
the continuation reaches the head while standing past it, but the head's read is the initial store
before the head label, which the dispatch does not re-run, so the head takes the preheader
(`anchor_kind=cycle_container reason=admissible`). The gate also requires the switch instruction to consume
the load's result, which is what keeps the head shape distinct from a reader in the arm. The root
proof still guards every non-head reader; its independent work is pinned by
`zfn-register-value-load-root-in-loop` in the `register-value-load` gate.
Every pin also requires each parameter load's result to be read: standing in the expected block is not
a placement, and a load that serves nobody is exactly the shape a reader re-pointed by another rewrite
leaves behind (the prologue's all-uses sweep across a cleanup or preheader reader is the case that
produced it). The cases also prove the parameter slot is read-only: a store through the slot pointer
would make later loads observe a different value than the load that filled them.

The frame prints its parameter slots after the `i8` program counter and its padding field, so the
slots of a case with P parameters are fields 2 .. 2+P-1 in declaration order; the case table carries
P and a load through any other field (a value container) is not a parameter read. A rename of the
case or its worker fails the symbol lookup rather than passing silently.

Usage:
    python3 work/gates/check-param-load.py [run-dir]

The optional run directory is a previous `run_pins` output: the gate then reads it instead of
compiling the pins, which is how the teeth sweep doctors one event line and re-checks the verdict.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    BLOCK,
    LOAD,
    STORE,
    VALUE,
    cancel_guard_targets,
    function_body,
    load_result_is_read,
    load_use_count,
    reachable_blocks,
)
from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-param-load"
CASES = (
    ("zfn-param-late-done", "late", 1),
    ("zfn-param-sparse-read", "entry-anchor", 1),
    ("zfn-param-loop-switch", "switch-preheader", 1),
    ("zfn-param-switch-dispatch-after-yield", "reader", 1),
    ("zfn-param-both-mut", "both", 1),
    ("zfn-param-natural-loop", "preheader", 2),
    ("zfn-param-yield-before-loop", "preheader-continuation", 2),
    ("zfn-param-yield-tail", "reader", 1),
    ("zfn-param-break-loop", "reader", 1),
    ("zfn-param-zcall-loop", "entry-anchor", 1),
    ("zfn-param-cleanup-outside", "cleanup-body", 1),
    ("zfn-param-cleanup-loop", "cleanup-entry-reuse", 1),
    ("zfn-param-cleanup-inner-loop", "cleanup-entry", 1),
    ("zfn-param-cleanup-multi-root", "cleanup-entry-reuse", 1),
    ("zfn-param-cleanup-two-params", "cleanup-body", 2),
    ("zfn-param-cleanup-conditional", "cleanup-arm", 2),
    ("zfn-param-cleanup-two-reads", "cleanup-two-reads", 1),
    ("zfn-param-two-reads-one-block", "one-body", 1),
    ("zfn-param-loop-after-zcall", "preheader-pair", 1),
    ("zfn-param-loop-switch-zcall", "switch-head-preheader", 1),
    ("zfn-param-body-before-loop", "body-before-loop", 2),
    ("zfn-param-branch-merge", "branch", 1),
    ("zfn-param-two-loops", "two-loops", 2),
    ("zfn-param-two-loops-skippable", "branch-two-loops", 2),
    ("zfn-param-entry-load-delivery", "entry-load-delivery", 2),
)
# The frame prints its parameter slots after the pc and its padding field, so the slots of a case
# with P parameters are fields 2 .. 2+P-1, in declaration order. Later fields are value containers,
# not parameters, and are deliberately not matched.
PARAM_FIELD_BASE = 2
PARAM_GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds .*?, ptr (" + VALUE + r"), i32 0, i32 (\d+)$"
)
PARAM_EVENT = re.compile(
    r"param-load: func=(\d+) def=(\d+) body_id=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) "
    r"readers=(\d+) loads=(\d+)(?: reason=([a-z-]+))?"
)
PLAN = re.compile(r"plan: func=(\d+) air_len=(\d+)")


def scan_param_access(body: str, param_fields: set[int]) -> tuple[list[tuple[int, str, str, int]], list[str]]:
    """The field, block, text and line index of every parameter load, and every store through a slot."""
    gepts: dict[str, int] = {}
    block = "?"
    for line in body.splitlines():
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        gep = PARAM_GEP.match(line)
        if gep is not None and int(gep.group(3)) in param_fields:
            gepts[gep.group(1)] = int(gep.group(3))
    loads: list[tuple[int, str, str, int]] = []
    stores: list[str] = []
    block = "?"
    for index, line in enumerate(body.splitlines()):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        load = LOAD.match(line)
        if load is not None and load.group(2) in gepts:
            loads.append((gepts[load.group(2)], block, line.strip(), index))
        store = STORE.match(line)
        if store is not None and store.group(1) in gepts:
            stores.append(line.strip())
    return loads, stores


def block_bounds(lines: list[str], name: str) -> tuple[int, int] | None:
    start = None
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None and label.group(1) == name:
            start = index
            break
    if start is None:
        return None
    end = len(lines)
    for index in range(start + 1, len(lines)):
        if BLOCK.match(lines[index]) is not None:
            end = index
            break
    return start, end


def block_of_line(lines: list[str], index: int) -> str:
    """The name of the block that holds the line at `index`."""
    block = "?"
    for at, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
        if at == index:
            return block
    return block


def switch_block_after(body: str, load_line: int) -> str | None:
    """The block of the first switch after the load, or None when the read has no cycle head."""
    block = "?"
    for index, line in enumerate(body.splitlines()):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        if index > load_line and line.lstrip().startswith("switch "):
            return block
    return None


BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def block_branch_targets(body: str, block: str) -> set[str]:
    lines = body.splitlines()
    bounds = block_bounds(lines, block)
    if bounds is None:
        return set()
    start, end = bounds
    targets: set[str] = set()
    for line in lines[start:end]:
        if re.search(r"\bbr\b", line) is None:
            continue
        targets.update(BRANCH_TARGET.findall(line))
    return targets


def block_branches_to(body: str, block: str, target: str) -> bool:
    return target in block_branch_targets(body, block)


def back_edge_targets(body: str) -> set[str]:
    lines = body.splitlines()
    starts: dict[str, int] = {}
    block = "?"
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            starts[block] = index
    targets: set[str] = set()
    block = "?"
    for line in lines:
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
            continue
        if re.search(r"\bbr\b", line) is None:
            continue
        for target in BRANCH_TARGET.findall(line):
            if target in starts and starts[target] < starts[block]:
                targets.add(target)
    return targets


def is_preheader(body: str, block: str) -> bool:
    return bool(block_branch_targets(body, block) & back_edge_targets(body))


COLD_MARKER = re.compile(r"^call void @llvm\.assume\(i1 true\)(?: #\d+)?")


def cleanup_entry_block(body: str, targets: set[str]) -> str | None:
    """The block holding the cleanup body's first instruction.

    The cancel guard branches to a block that may only forward into the body (`br label %...`), as
    a conditional cleanup does: the entry load would be spliced in front of the body's first member,
    which is in the block the forwarding chain reaches, not in the target itself. A cold cleanup
    arm carries the marker call at its label's entry; the marker is not body work, so the forwarder
    test skips it.
    """
    lines = body.splitlines()
    for start_block in sorted(targets):
        block = start_block
        seen: set[str] = set()
        while block not in seen:
            seen.add(block)
            span = block_bounds(lines, block)
            if span is None:
                return None
            start, end = span
            instructions = [
                line.strip() for line in lines[start + 1:end]
                if line.strip() and COLD_MARKER.match(line.strip()) is None
            ]
            if not instructions:
                return block
            if len(instructions) == 1 and instructions[0].startswith("br label %"):
                label = BRANCH_TARGET.search(instructions[0])
                if label is None:
                    return None
                block = label.group(1)
                continue
            return block
    return None


def conditional_targets(body: str, block: str) -> set[str]:
    """The arms a conditional branch in `block` opens, empty for any other terminator."""
    lines = body.splitlines()
    span = block_bounds(lines, block)
    if span is None:
        return set()
    start, end = span
    terminator = ""
    for line in reversed(lines[start:end]):
        if line.strip():
            terminator = line.strip()
            break
    if not terminator.startswith("br i1"):
        return set()
    return set(BRANCH_TARGET.findall(terminator))


def cleanup_body_loads(case: str, body: str, param_fields: set[int],
                       by_field: dict[int, list[tuple[str, str, int]]]):
    """The one cancel-target load of every parameter field, from the IR blocks.

    The cancel targets are the blocks the guard enters for a cancel; a body that lays one load in
    that region has exactly one per field there. More than one would be the multi-group shape the
    entry fallback serves, and none would mean the placement never happened.
    """
    targets = cancel_guard_targets(body)
    if not targets:
        sys.exit(f"{case}: no cancel guard target in the IR")
    if set(by_field) != param_fields:
        sys.exit(f"{case}: loads through fields {sorted(by_field)}, expected {sorted(param_fields)}")
    found: dict[int, tuple[str, str, int]] = {}
    for field, field_loads in sorted(by_field.items()):
        in_targets = [entry for entry in field_loads if entry[0] in targets]
        if len(in_targets) != 1:
            sys.exit(
                f"{case}: field {field} has {len(in_targets)} cleanup load(s) in cancel targets "
                f"{sorted(targets)}: blocks={[block for block, _, _ in field_loads]}"
            )
        found[field] = in_targets[0]
    return found


def worker_func(log: str) -> int:
    """The function whose AIR is largest in this compile log: the case's worker.

    A pin compiles the worker and its helper zfns into one log, and a helper has its own
    `param-load` lines. The worker is the entry point that contains the loop, call or defer under
    test, so its AIR is the longest; a helper is small. The gate names the selected function in
    every failure instead of guessing per shape.
    """
    plans = [(int(match.group(1)), int(match.group(2))) for match in PLAN.finditer(log)]
    if not plans:
        sys.exit("no plan line in the compile log: the worker was not lowered")
    return max(plans, key=lambda plan: plan[1])[0]


def param_events(log: str, func: int) -> list[re.Match]:
    return [match for match in PARAM_EVENT.finditer(log) if int(match.group(1)) == func]


def switch_head_consumes(body: str, load_line: int, load_text: str) -> bool:
    """Whether the switch head dispatches on a slot the load's value was stored into.

    `switch (k)` is lowered as an initial store of `k` into the loop-switch slot, then a head that
    loads that slot and dispatches. The parameter load therefore feeds the store, not the switch
    instruction directly; requiring a direct operand would reject the very shape this pin is for.
    """
    result = load_text.split("=", 1)[0].strip()
    if not result.startswith("%"):
        return False
    value = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])")
    lines = body.splitlines()
    slots: set[str] = set()
    switch_line = None
    for index in range(load_line + 1, len(lines)):
        line = lines[index]
        if line.lstrip().startswith("switch "):
            switch_line = index
            break
        if value.search(line):
            store = re.match(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")", line)
            if store is not None:
                slots.add(store.group(1))
    if switch_line is None or not slots:
        return False
    operand = re.match(r"^\s*switch \S+ (" + VALUE + r"),", lines[switch_line])
    if operand is None:
        return False
    head_value = operand.group(1)
    head_use = re.compile(r"(?<![-A-Za-z$._0-9])" + re.escape(head_value) + r"(?![-A-Za-z$._0-9])")
    for index in range(switch_line - 1, load_line, -1):
        line = lines[index]
        if not head_use.search(line):
            continue
        load = re.match(r"^\s*" + re.escape(head_value) + r" = load\b[^\n]*\bptr (" + VALUE + r")", line)
        if load is not None and load.group(1) in slots:
            return True
    return False


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-param-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
        pins = Pins(run_dir=run_dir, rc=0, output="")
    else:
        # One engine run for every pin, so the nineteen compiles overlap at the engine's slot count.
        # The module has to be per case and the flag that writes it takes one path per invocation,
        # which is what ZIG_CO_IR is for: with no plan each case is its own unit, so the engine names
        # the module after it (`t_<case>.pre.ll`, the module the lowering pass emits). One invocation
        # per case would compile them one after another and pay the engine's start-up nineteen times.
        pins = run_pins(tuple(case for case, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
    for case, shape, params in CASES:
        ir_path = pins.run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing {ir_path}: the engine kept no module for {case}")
        ir = ir_path.read_text(errors="replace")
        symbol = f"{case}.worker"
        try:
            body = function_body(ir, symbol)
        except ValueError as error:
            sys.exit(f"{ir_path.name}: {error}")
        if body is None:
            sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")
        log = pins.text(case)
        func = worker_func(log)
        events = param_events(log, func)
        # A cleanup row names its body; the ordinary row always names body 0, the parameter's own
        # body. Classifying by body id keeps a body-local row (def_reader/body_first) out of the
        # per-definition map even though its anchor kind is shared with ordinary rows.
        cleanup = [event for event in events if int(event.group(3)) != 0]
        ordinary = [event for event in events if int(event.group(3)) == 0]
        events_by_def = {int(event.group(2)): event for event in ordinary}
        if len(events_by_def) != len(ordinary):
            sys.exit(f"{case}: two ordinary param-load lines name the same def in func {func}")

        def expect_event(def_idx: int, *, kind: str, readers: int | None = None,
                         loads: int | None = None, reason: str | None = None):
            event = events_by_def.get(def_idx)
            if event is None:
                sys.exit(f"{case}: no param-load line for def={def_idx} in func {func}")
            got_kind = event.group(5)
            if got_kind != kind:
                sys.exit(f"{case}: def={def_idx} anchor_kind={got_kind}, expected {kind}: {event.group(0)}")
            if readers is not None and int(event.group(6)) != readers:
                sys.exit(f"{case}: def={def_idx} readers={event.group(6)}, expected {readers}: {event.group(0)}")
            if loads is not None and int(event.group(7)) != loads:
                sys.exit(f"{case}: def={def_idx} loads={event.group(7)}, expected {loads}: {event.group(0)}")
            if reason is not None and event.group(8) != reason:
                sys.exit(f"{case}: def={def_idx} reason={event.group(8)}, expected {reason}: {event.group(0)}")
            return event

        param_fields = set(range(PARAM_FIELD_BASE, PARAM_FIELD_BASE + params))
        loads, stores = scan_param_access(body, param_fields)
        if stores:
            sys.exit(f"{case} stores through the parameter slot: " + "; ".join(stores[:3]))
        blocks = [block for _, block, _, _ in loads]
        print(f"{case}: shape={shape} loads={len(loads)} blocks={','.join(blocks)}")
        # Whatever the shape, a load nobody reads is a placement that did not happen: the reader it
        # was hung for had already been re-pointed, so the redirect found nothing to rewrite.
        unread = [block for _, block, line, _ in loads if not load_result_is_read(body, line)]
        if unread:
            sys.exit(
                f"{case}: parameter load read by nothing in {unread}: the reader was re-pointed by "
                "an earlier rewrite, so this placement did not happen"
            )
        by_field: dict[int, list[tuple[str, str, int]]] = {}
        for field, block, line, index in loads:
            by_field.setdefault(field, []).append((block, line, index))

        if shape == "late":
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one load outside Entry, found {len(loads)} in {blocks}")
            expect_event(0, kind="def_reader", readers=1, loads=1)
        elif shape == "entry-anchor":
            # The entry fallback: a repeating group whose preheader proof failed. The load runs once
            # per drive, and the event names which of the two proofs refused the container.
            if len(loads) != 1 or blocks[0] != "Entry":
                sys.exit(f"{case}: expected one entry load in Entry, found {len(loads)} in {blocks}")
            event = expect_event(0, kind="entry", readers=1, loads=1)
            if event.group(8) not in ("root-not-before", "anchor-crosses-suspend"):
                sys.exit(f"{case}: the entry fallback does not name a refused preheader proof")
        elif shape in ("preheader", "preheader-continuation"):
            # Every read of every parameter in the loop shares the one container preheader.
            if len(loads) != params:
                sys.exit(f"{case}: expected one preheader load per parameter ({params}), found {len(loads)} in {blocks}")
            for block in blocks:
                if not is_preheader(body, block):
                    sys.exit(f"{case}: block {block} does not branch to a back-edge target")
            anchors = {int(event.group(4)) for event in events_by_def.values()}
            if len(anchors) != 1:
                sys.exit(f"{case}: the parameter preheaders name {sorted(anchors)}, not one container")
            for def_idx in range(params):
                expect_event(def_idx, kind="cycle_container", readers=1, loads=1, reason="admissible")
        elif shape == "switch-preheader":
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            expect_event(0, kind="cycle_container", readers=1, loads=1, reason="admissible")
            switch_block = switch_block_after(body, loads[0][3])
            if switch_block is None or switch_block == blocks[0]:
                sys.exit(f"{case}: the load is not in a block before a switch head (block {blocks[0]})")
            if not block_branches_to(body, blocks[0], switch_block):
                sys.exit(f"{case}: block {blocks[0]} does not branch to the switch head {switch_block}")
        elif shape == "switch-head-preheader":
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            expect_event(0, kind="cycle_container", readers=1, loads=1, reason="admissible")
            switch_block = switch_block_after(body, loads[0][3])
            if switch_block is None or switch_block == blocks[0]:
                sys.exit(f"{case}: the load is not in a block before a switch head (block {blocks[0]})")
            if not block_branches_to(body, blocks[0], switch_block):
                sys.exit(f"{case}: block {blocks[0]} does not branch to the switch head {switch_block}")
            # The head is its own reader: the switch dispatches on the loaded value. A reader in an
            # arm would load after the switch and never feed the dispatch, which is the shape this
            # pin keeps distinct from the admissible head.
            if not switch_head_consumes(body, loads[0][3], loads[0][2]):
                sys.exit(f"{case}: the switch does not dispatch on the load's result: {blocks}")
        elif shape == "reader":
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one reader load outside Entry, found {len(loads)} in {blocks}")
            if is_preheader(body, blocks[0]):
                sys.exit(f"{case}: reader load in block {blocks[0]} looks like a preheader")
            expect_event(0, kind="def_reader", readers=1, loads=1)
        elif shape == "both":
            if len(loads) != 2 or "Entry" in blocks or len(set(blocks)) != 2:
                sys.exit(f"{case}: expected one load in each side block, found {len(loads)} in {blocks}")
            expect_event(0, kind="def_reader", readers=2, loads=2)
        elif shape == "one-body":
            # Two readers of one parameter in one block: one load, and it has to be the load both of
            # them read -- a load per reader is what this pin exists to see gone, and a load nobody
            # shares is the shape an anchor moved past a reader leaves behind.
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one reader load outside Entry, found {len(loads)} in {blocks}")
            if is_preheader(body, blocks[0]):
                sys.exit(f"{case}: reader load in block {blocks[0]} looks like a preheader")
            readers = load_use_count(body, loads[0][2])
            if readers < 2:
                sys.exit(f"{case}: the load has {readers} use(s): it serves one reader, not the body")
            expect_event(0, kind="body_first", readers=2, loads=1)
        elif shape == "branch":
            # One read inside an `if` arm and one behind the join. The arm body is not single-entry,
            # so its reader cannot anchor the join read; the conditional branch in front of both can,
            # and it runs on every path either read takes.
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one load outside Entry, found {len(loads)} in {blocks}")
            if is_preheader(body, blocks[0]):
                sys.exit(f"{case}: the branch load in {blocks[0]} is a preheader")
            event = expect_event(0, kind="branch", readers=2, loads=1)
            lines = body.splitlines()
            span = block_bounds(lines, blocks[0])
            if span is None:
                sys.exit(f"{case}: the load's block {blocks[0]} is not in the IR")
            start, end = span
            terminator = ""
            for line in reversed(lines[start:end]):
                if line.strip():
                    terminator = line.strip()
                    break
            if not terminator.startswith("br i1"):
                sys.exit(f"{case}: the load stands in front of `{terminator[:60]}`, not a conditional branch")
            if int(event.group(4)) <= int(event.group(2)):
                sys.exit(f"{case}: the branch anchor is not behind the parameter definition")
            result = loads[0][2].split("=", 1)[0].strip()
            read_blocks = {
                block_of_line(lines, index)
                for index, line in enumerate(lines)
                if re.search(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])", line)
                and line.strip() != loads[0][2].strip()
            }
            if len(read_blocks) < 2:
                sys.exit(f"{case}: the branch load is read in {sorted(read_blocks)}, so it does not serve both sides")
        elif shape == "entry-load-delivery":
            # `p`'s loop reader forces the entry load; its store destination must reuse it. The
            # store is not a reader, so a second load at the continuation is visible only in the
            # IR and in the field's load count, not in the `param-load` readers/loads pair.
            field_loads = by_field.get(PARAM_FIELD_BASE, [])
            if len(field_loads) != 1 or field_loads[0][0] != "Entry":
                sys.exit(
                    f"{case}: parameter field {PARAM_FIELD_BASE} has loads in "
                    f"{[(block, line) for block, line, _ in field_loads]}, expected one in Entry"
                )
            event = expect_event(0, kind="entry", readers=2, loads=1)
            if event.group(8) not in ("root-not-before", "anchor-crosses-suspend"):
                sys.exit(f"{case}: the entry load does not name a refused preheader proof")
        elif shape == "body-before-loop":
            # `n` is read only in the loop condition, so it takes the container preheader; `k` is
            # read before the loop and again inside it, and the pre-loop reader covers the loop
            # reader in one segment, so the loop adds no second load.
            if len(loads) != 2:
                sys.exit(f"{case}: expected two parameter loads (n, k), found {len(loads)} in {blocks}")
            if set(by_field) != param_fields:
                sys.exit(f"{case}: loads through fields {sorted(by_field)}, expected {sorted(param_fields)}")
            for field, field_loads in by_field.items():
                if len(field_loads) != 1:
                    sys.exit(f"{case}: field {field} has {len(field_loads)} loads, expected one")
            n_block, _, _ = by_field[PARAM_FIELD_BASE][0]
            k_block, k_line, _ = by_field[PARAM_FIELD_BASE + 1][0]
            if not is_preheader(body, n_block):
                sys.exit(f"{case}: the loop-condition load in {n_block} is not a preheader")
            if k_block == "Entry" or is_preheader(body, k_block):
                sys.exit(f"{case}: the pre-loop reader in {k_block} moved to a cycle anchor")
            if load_use_count(body, k_line) < 2:
                sys.exit(f"{case}: the pre-loop load serves one reader, not the loop's reader too")
            expect_event(0, kind="cycle_container", readers=1, loads=1, reason="admissible")
            expect_event(1, kind="body_first", readers=2, loads=1)
        elif shape == "preheader-pair":
            # One loop, two sources: the parameter's preheader load and the call result's framed
            # load have to stand on the same container. Two halves of one rule naming two anchors is
            # the defect this pin exists for, and comparing the ids is the only way to see it -- each
            # half on its own is admissible.
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            event = expect_event(0, kind="cycle_container", readers=1, loads=1, reason="admissible")
            if not is_preheader(body, blocks[0]):
                sys.exit(f"{case}: block {blocks[0]} does not branch to a back-edge target")
            anchors = {
                int(match.group(1))
                for match in re.finditer(
                    r"call-result-load: def=\d+ anchor=(\d+) anchor_kind=cycle_container", log
                )
            }
            if int(event.group(4)) not in anchors:
                sys.exit(
                    f"{case}: the parameter's preheader names container {event.group(4)} while the "
                    f"call result reads back from {sorted(anchors) or 'no container'}"
                )
        elif shape == "two-loops":
            # Two sequential, unconditional loops read each parameter once. The first loop's
            # preheader dominates the second loop, so one load per parameter serves both; two loads
            # means the grouping never re-read the anchors the preheader step produced. Requiring
            # every load in one block and read more than once separates this from a rule that moved
            # the merge but kept the load in each loop.
            if len(loads) != params:
                sys.exit(
                    f"{case}: expected one preheader load per parameter ({params}), found "
                    f"{len(loads)} in {blocks}"
                )
            if len(set(blocks)) != 1:
                sys.exit(f"{case}: the parameters' loads stand in {sorted(set(blocks))}, not one preheader")
            if not is_preheader(body, blocks[0]):
                sys.exit(f"{case}: block {blocks[0]} does not branch to a back-edge target")
            for field, block, line, _ in loads:
                if load_use_count(body, line) < 2:
                    sys.exit(
                        f"{case}: the field {field} load in {block} serves one reader, not both "
                        "loops"
                    )
            for def_idx in range(params):
                expect_event(def_idx, kind="cycle_container", readers=2, loads=1, reason="admissible")
        elif shape == "branch-two-loops":
            # The first loop stands behind a braced `if` arm, so its preheader cannot serve the
            # second loop's reader and the forward merge refuses; the branch above the arm dominates
            # both loops, and the taken path reads both groups, so one load in front of the branch
            # serves both loops. The other load is `first`'s own condition read in that block.
            if len(loads) != 2 or len(set(blocks)) != 1:
                sys.exit(
                    f"{case}: expected two loads in one block outside Entry, found {len(loads)} "
                    f"in {blocks}"
                )
            if blocks[0] == "Entry" or is_preheader(body, blocks[0]):
                sys.exit(f"{case}: the shared loads stand in {blocks[0]}, not in front of the branch")
            lines = body.splitlines()
            span = block_bounds(lines, blocks[0])
            if span is None:
                sys.exit(f"{case}: the load's block {blocks[0]} is not in the IR")
            start, end = span
            terminator = ""
            for line in reversed(lines[start:end]):
                if line.strip():
                    terminator = line.strip()
                    break
            if not terminator.startswith("br i1"):
                sys.exit(
                    f"{case}: the loads stand in front of `{terminator[:60]}`, not a conditional "
                    "branch"
                )
            event = expect_event(0, kind="branch", readers=2, loads=1)
            flag_event = expect_event(1, kind="def_reader", readers=1, loads=1)
            if event.group(4) != flag_event.group(4):
                sys.exit(
                    f"{case}: the loop parameter is anchored at {event.group(4)} and the condition "
                    f"read at {flag_event.group(4)}, not one branch"
                )
            k_loads = by_field.get(PARAM_FIELD_BASE, [])
            if len(k_loads) != 1:
                sys.exit(
                    f"{case}: the loop parameter has {len(k_loads)} load(s) in "
                    f"{[(block, line) for block, line, _ in k_loads]}, expected one at the branch"
                )
            result = k_loads[0][1].split("=", 1)[0].strip()
            read_blocks = {
                block_of_line(lines, index)
                for index, line in enumerate(lines)
                if re.search(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])", line)
                and line.strip() != k_loads[0][1].strip()
            }
            if len(read_blocks) < 2:
                sys.exit(
                    f"{case}: the branch load is read in {sorted(read_blocks)}, so it does not serve "
                    "both loops"
                )
        elif shape == "cleanup-entry":
            # The cleanup body owns its load because no entry load exists, and the one body anchor
            # it has would repeat: the entry row is the rule's answer, not a fallback from a refused
            # proof. The event count and the IR's cancel-target loads are the two views of the same
            # placement.
            if not cleanup:
                sys.exit(f"{case}: no cleanup-entry param-load event in the compile log")
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            cleanup_blocks = [block for block in blocks if block in targets]
            if len(cleanup_blocks) != len(cleanup):
                sys.exit(
                    f"{case}: {len(cleanup)} cleanup load event(s) but {len(cleanup_blocks)} "
                    f"parameter load(s) in cancel targets {sorted(targets)}: blocks={blocks}"
                )
            if len(set(cleanup_blocks)) != len(cleanup_blocks):
                sys.exit(f"{case}: more than one cleanup load in a body entry: {cleanup_blocks}")
            if "Entry" in cleanup_blocks:
                sys.exit(f"{case}: a cleanup load stayed in Entry: {cleanup_blocks}")
            for event in cleanup:
                if event.group(5) != "cleanup_entry":
                    sys.exit(f"{case}: cleanup row kind {event.group(5)}, expected cleanup_entry")
                if int(event.group(6)) < 1:
                    sys.exit(f"{case}: a cleanup load has no reader: {event.group(0)}")
        elif shape == "cleanup-body":
            # One anchor covers the body's readers and none repeats, so the load rides there
            # instead of at the cleanup entry. The per-body row names the surviving anchor kind,
            # and the IR has exactly one load per field in the cancel region.
            if not cleanup:
                sys.exit(f"{case}: no cleanup body laid a load of its own")
            for event in cleanup:
                if event.group(5) not in ("def_reader", "body_first"):
                    sys.exit(
                        f"{case}: cleanup row kind {event.group(5)} is not the covering body "
                        f"anchor the rule should choose: {event.group(0)}"
                    )
                if int(event.group(7)) != 1:
                    sys.exit(f"{case}: cleanup row loads={event.group(7)}, expected one")
            loads_in_body = cleanup_body_loads(case, body, param_fields, by_field)
            if len(cleanup) != len(loads_in_body):
                sys.exit(
                    f"{case}: {len(cleanup)} cleanup row(s) for {len(loads_in_body)} field "
                    f"load(s) in the cancel region: blocks={blocks}"
                )
            if case == "zfn-param-cleanup-outside":
                expect_event(0, kind="def_reader", readers=3, loads=3)
            elif case == "zfn-param-cleanup-two-params":
                for def_idx in range(params):
                    expect_event(def_idx, kind="def_reader", readers=2, loads=2)
        elif shape == "cleanup-two-reads":
            # Two readers in one cleanup block share one load at the first of them: the same count
            # as the entry, and the callback's use count proves both readers ride it.
            if not cleanup:
                sys.exit(f"{case}: no cleanup body laid a load of its own")
            for event in cleanup:
                if event.group(5) != "body_first":
                    sys.exit(f"{case}: cleanup row kind {event.group(5)}, expected body_first")
                if int(event.group(6)) != 2:
                    sys.exit(f"{case}: the cleanup load serves {event.group(6)} reader(s), expected two")
            loads_in_body = cleanup_body_loads(case, body, param_fields, by_field)
            for field, (_, line, _) in loads_in_body.items():
                uses = load_use_count(body, line)
                if uses < 2:
                    sys.exit(f"{case}: the load through field {field} has {uses} use(s), so one reader does not share it")
            expect_event(0, kind="body_first", readers=4, loads=2)
        elif shape == "cleanup-arm":
            # A conditional reader moves into the arm, so a cancel that skips the arm reads
            # nothing. The entry would run the load on both cancels; the IR must show the load in a
            # conditional arm, not in the block holding the body's first instruction.
            if not cleanup:
                sys.exit(f"{case}: no cleanup body laid a load of its own")
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            entry_block = cleanup_entry_block(body, targets)
            if entry_block is None:
                sys.exit(f"{case}: no cleanup entry block in the IR")
            reachable: set[str] = set()
            lines = body.splitlines()
            for target in targets:
                reachable |= reachable_blocks(lines, target)
            field = PARAM_FIELD_BASE
            field_loads = [entry for entry in by_field.get(field, []) if entry[0] in reachable]
            if len(field_loads) != 1:
                sys.exit(f"{case}: field {field} carries {len(field_loads)} loads in the cleanup body, expected one")
            block = field_loads[0][0]
            if block == entry_block:
                sys.exit(
                    f"{case}: the load stands in the cleanup entry block {block}, so a skipped "
                    "arm still pays it"
                )
            arm_blocks: set[str] = set()
            for candidate in cancel_guard_targets(body) | {entry_block}:
                arm_blocks |= conditional_targets(body, candidate)
            for candidate in list(arm_blocks):
                arm_blocks |= conditional_targets(body, candidate)
            if block not in arm_blocks:
                sys.exit(f"{case}: the load stands in {block}, not in a conditional arm inside the cleanup")
            rows = [event for event in cleanup if int(event.group(2)) == 0]
            if len(rows) != 1 or rows[0].group(5) != "def_reader" or int(rows[0].group(6)) != 1:
                sys.exit(f"{case}: the conditional reader's row is not one def_reader row")
            for def_idx in range(params):
                expect_event(def_idx, kind="def_reader", readers=2, loads=2)
        elif shape == "cleanup-entry-reuse":
            # The entry load runs before the dispatch, so it already dominates every cleanup body
            # and every ordinary group. The cleanup readers and the ordinary readers name it, and a
            # second parameter load is the duplicate this pin exists to see gone; a
            # A cleanup-entry param-load row would report a load that is not there.
            if cleanup:
                sys.exit(
                    f"{case}: cleanup-entry param-load reports a load for a cleanup reader that should "
                    f"reuse the entry load: {cleanup[0].group(0)}"
                )
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            if len(loads) != 1 or blocks[0] != "Entry":
                sys.exit(
                    f"{case}: expected one entry load for every ordinary and cleanup reader, "
                    f"found {len(loads)} in {blocks}"
                )
            duplicates = [block for block in blocks if block in targets]
            if duplicates:
                sys.exit(
                    f"{case}: a cleanup load was laid down although the entry load dominates the "
                    f"cancel targets {sorted(targets)}: {duplicates}"
                )
            event = expect_event(0, kind="entry", loads=1)
            if event.group(8) not in ("root-not-before", "anchor-crosses-suspend"):
                sys.exit(f"{case}: the reusable entry load does not name a refused preheader proof")
        else:
            sys.exit(f"{case}: unknown shape {shape}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
