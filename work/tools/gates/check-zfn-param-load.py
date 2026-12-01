#!/usr/bin/env python3
"""Check where the lowering places a user parameter's frame load.

The prologue used to load every stored parameter before dispatch, so a drive that never reads the
parameter still paid the load. The placement rule now has four outcomes:

  * ordinary readers that execute at most once in a drive: one shared field pointer in the prologue
    and one load at the earliest anchor that reaches its readers (the same body, a dominating block,
    or an ancestor body); a reader-free drive pays nothing;
  * an ordinary reader repeats in a drive and one enclosing cycle container can serve it -- every
    non-head drive root that reaches the container stands at or before it, and no suspend point stands
    between the container and the reader: one load in the container's preheader, which a dispatch or
    loop back edge skips. The head reader (`user == container`) is exempt from the root proof: its
    parameter read is the initial store before the head label, and a dispatch jumps to that label
    without re-running the store;
  * a cleanup reader runs in a body the cancel arm enters at most once per task: one load at the
    cleanup body's first member, regardless of loops around or inside the cleanup. When the
    parameter already has a prologue load, that load dominates the cleanup entry and the cleanup
    readers reuse it instead, so the frame field is loaded once per drive.
  * an ordinary reader repeats in a drive with no such container (a root past the container, or a
    suspension between the container and the reader), or its body/entry cannot be resolved: one
    prologue load, because only the prologue dominates every entry.

This gate reads the pre-optimization IR of eighteen corpus cases. The four original shapes pin one
reader load (`late_done`), the prologue load that a resume inside the loop can force
(`sparse_read`), the switch-head preheader (`loop_switch`), and one load per side (`both_mut`). The
eleven boundary shapes pin a dispatch after a yield, a natural loop before the yields, a
yield-before-loop continuation-root preheader, a yield-tail loop, a loop that breaks, a loop with a
zcall, four cleanup cases (owner outside a loop, a loop inside the cleanup body itself, an owner
inside a loop whose reader falls back to the prologue, and a cleanup reader sharing the parameter
with a multi-root cycle reader), and one cleanup body reading two parameters, which carries one load
per parameter in front of the same first member. Of the four cleanup cases, the latter two already
have a prologue load and must reuse it instead of laying a second load on the cancel arm. The
sixteenth pin covers the body grouping: two readers of one parameter in one block
share one load at the earlier of them, and the gate requires that load to have more than one use --
the one shape here where the number of uses is the point, because the load used to be one per
reader.

The last two pins carry the preheader proof itself, because a placement rule that answers a shape
two ways can be right on either side and wrong as a rule. `loop-after-zcall` reads a parameter and a
call result in one loop behind a call: both halves must name the same container, and the gate
compares the parameter's `param-load-placement` container with the result's `call-result-load`
anchor. `loop-switch-zcall` reads the parameter as a loop-switch head's operand and puts the call in
an arm: the continuation reaches the head while standing past it, but the head's read is the initial
store before the head label, which the dispatch does not re-run, so the head takes the preheader
(`placement=preheader reason=admissible`). The reader is the switch itself, so `user == container`
skips both proofs; the case requires the event's `container` and `reader` to be the same id, which is
what keeps the head shape distinct from a reader in the arm. The root proof still guards every
non-head reader; its independent work is pinned by `zfn-register-value-load-root-in-loop` in the
`register-value-load` gate.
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
    python3 work/tools/gates/check-zfn-param-load.py [run-dir]

The optional run directory is a previous `run_pins` output: the gate then reads it instead of
compiling the pins, which is how the teeth sweep doctors one event line and re-checks the verdict.
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import Pins, run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-zfn-param-load"
CASES = (
    ("zfn-param-late-done", "late", 1),
    ("zfn-param-sparse-read", "prologue-anchor", 1),
    ("zfn-param-loop-switch", "switch-preheader", 1),
    ("zfn-param-switch-dispatch-after-yield", "reader", 1),
    ("zfn-param-both-mut", "both", 1),
    ("zfn-param-natural-loop", "preheader", 1),
    ("zfn-param-yield-before-loop", "preheader-continuation", 1),
    ("zfn-param-yield-tail", "reader", 1),
    ("zfn-param-break-loop", "reader", 1),
    ("zfn-param-zcall-loop", "prologue-anchor", 1),
    ("zfn-param-cleanup-outside", "cleanup-entry", 1),
    ("zfn-param-cleanup-loop", "cleanup-entry-reuse", 1),
    ("zfn-param-cleanup-inner-loop", "cleanup-entry", 1),
    ("zfn-param-cleanup-multi-root", "cleanup-entry-reuse", 1),
    ("zfn-param-cleanup-two-params", "cleanup-entry-multi", 2),
    ("zfn-param-two-reads-one-block", "one-body", 1),
    ("zfn-param-loop-after-zcall", "preheader-pair", 1),
    ("zfn-param-loop-switch-zcall", "switch-head-preheader", 1),
)
VALUE = r"%[-A-Za-z$._0-9]+"
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
# The frame prints its parameter slots after the pc and its padding field, so the slots of a case
# with P parameters are fields 2 .. 2+P-1, in declaration order. Later fields are value containers,
# not parameters, and are deliberately not matched.
PARAM_FIELD_BASE = 2
PARAM_GEP = re.compile(
    r"^\s*(" + VALUE + r") = getelementptr inbounds .*?, ptr (" + VALUE + r"), i32 0, i32 (\d+)$"
)
LOAD = re.compile(r"^\s*(" + VALUE + r") = load\b[^\n]*\bptr (" + VALUE + r")")
STORE = re.compile(r"^\s*store\b[^\n]*\bptr (" + VALUE + r")")
# The cancel guard: a field pointer into the Task type, loaded as `i1`, then branched with the
# canceling prong first. The true target is the cleanup body the guard enters.
TASK_GEP = re.compile(r'^\s*(' + VALUE + r') = getelementptr inbounds %"ztask\.Task\([^"]*\)", ptr ' + VALUE + r", i32 0, i32 \d+")
CANCEL_LOAD = re.compile(r"^\s*(" + VALUE + r") = load i1, ptr (" + VALUE + r")")
CANCEL_BRANCH = re.compile(r"^\s*br i1 (" + VALUE + r"), label %([A-Za-z_][-A-Za-z0-9_.$]*), label %")
CLEANUP_EVENT = re.compile(r"param-cleanup-load: body_id=(\d+) param_inst=(\d+) first_inst=(\d+) reader_count=(\d+) placement=cleanup-entry")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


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


def load_result_is_read(body: str, load_line: str) -> bool:
    """Whether some other instruction in the body names the value this load defines.

    Existence in the right block says where the load stands, not that anyone reads it: a reader
    whose operand an earlier rewrite already replaced leaves its own load dead, and a dead load is
    exactly what a placement that did not happen looks like.
    """
    result = load_line.split("=", 1)[0].strip()
    if not result.startswith("%"):
        return False
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return len(re.findall(pattern, body)) > 1


def load_use_count(body: str, load_line: str) -> int:
    """How many instructions name the value this load defines (the load's own line excluded)."""
    result = load_line.split("=", 1)[0].strip()
    if not result.startswith("%"):
        return 0
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return sum(1 for line in body.splitlines() if re.search(pattern, line) and line.strip() != load_line)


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


def cancel_guard_targets(body: str) -> set[str]:
    """The blocks a cancel guard branches to when `task.canceling` is set."""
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


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-zfn-param-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
        pins = Pins(run_dir=run_dir, rc=0, output="")
    else:
        # One engine run for every pin, so the eighteen compiles overlap at the engine's slot count.
        # The module has to be per case and the flag that writes it takes one path per invocation,
        # which is what ZIG_CO_IR is for: with no plan each case is its own unit, so the engine names
        # the module after it (`t_<case>.pre.ll`, the module the lowering pass emits). One invocation
        # per case would compile them one after another and pay the engine's start-up eighteen times.
        pins = run_pins(tuple(case for case, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
    for case, shape, params in CASES:
        ir_path = pins.run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing {ir_path}: the engine kept no module for {case}")
        ir = ir_path.read_text(errors="replace")
        symbol = f"{case}.worker"
        body = function_body(ir, symbol)
        if body is None:
            sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")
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
        if shape == "late":
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one load outside Entry, found {len(loads)} in {blocks}")
        elif shape == "prologue-anchor":
            # The anchor proof's refusal: a suspension between the container and the reader. The
            # root proof's independent work is pinned by the register-value counterexample
            # `zfn-register-value-load-root-in-loop`; no non-head parameter shape in the corpus is
            # refused by the root proof alone.
            if len(loads) != 1 or blocks[0] != "Entry":
                sys.exit(f"{case}: expected one prologue load in Entry, found {len(loads)} in {blocks}")
            log = pins.text(case)
            if "reason=anchor-crosses-suspend" not in log:
                sys.exit(f"{case}: the prologue fallback does not name anchor-crosses-suspend")
            if "placement=preheader" in log:
                sys.exit(f"{case}: a cycle reader kept a preheader load while the fallback is the pin")
        elif shape == "preheader":
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            if not is_preheader(body, blocks[0]):
                sys.exit(f"{case}: block {blocks[0]} does not branch to a back-edge target")
        elif shape == "preheader-continuation":
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            if not is_preheader(body, blocks[0]):
                sys.exit(f"{case}: block {blocks[0]} does not branch to a back-edge target")
            log = pins.text(case)
            if "param-load-placement:" not in log:
                sys.exit(f"{case}: no param-load-placement line in the compile log")
            # The continuation root is the only drive entry that reaches this reader, and it stands
            # before the container, so both proofs hold. `admissible` is what says so now that the
            # transcript names the failing proof rather than the root-set class.
            if "reason=admissible" not in log:
                sys.exit(f"{case}: a cycle reader lost its preheader proof")
            if "placement=prologue" in log:
                sys.exit(f"{case}: a cycle reader fell back to the prologue")
            if "placement=preheader" not in log:
                sys.exit(f"{case}: no cycle reader was placed in a preheader")
        elif shape in ("switch-preheader", "switch-head-preheader"):
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            switch_block = switch_block_after(body, loads[0][3])
            if switch_block is None or switch_block == blocks[0]:
                sys.exit(f"{case}: the load is not in a block before a switch head (block {blocks[0]})")
            if not block_branches_to(body, blocks[0], switch_block):
                sys.exit(f"{case}: block {blocks[0]} does not branch to the switch head {switch_block}")
            if shape == "switch-head-preheader":
                # The head is its own container; the equality is the case's shape, not an incidental
                # id. The head's parameter read is the initial store before the head label, and a
                # dispatch jumps to that label without re-running the store, so the preheader load is
                # admissible even though the call's continuation stands past the container.
                log = pins.text(case)
                decision = re.search(
                    r"param-load-placement: container=(\d+) reader=(\d+) placement=preheader "
                    r"reason=admissible",
                    log,
                )
                if decision is None:
                    sys.exit(f"{case}: the head preheader does not name admissible")
                if decision.group(1) != decision.group(2):
                    sys.exit(
                        f"{case}: the preheader reader {decision.group(2)} is not its own container "
                        f"{decision.group(1)}, so this is not the head shape"
                    )
        elif shape == "reader":
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one reader load outside Entry, found {len(loads)} in {blocks}")
            if is_preheader(body, blocks[0]):
                sys.exit(f"{case}: reader load in block {blocks[0]} looks like a preheader")
        elif shape == "preheader-pair":
            # One loop, two sources: the parameter's preheader load and the call result's framed
            # load have to stand on the same container. Two halves of one rule naming two anchors is
            # the defect this pin exists for, and comparing the ids is the only way to see it -- each
            # half on its own is admissible.
            if len(loads) != 1:
                sys.exit(f"{case}: expected one preheader load, found {len(loads)} in {blocks}")
            if not is_preheader(body, blocks[0]):
                sys.exit(f"{case}: block {blocks[0]} does not branch to a back-edge target")
            log = pins.text(case)
            decision = re.search(
                r"param-load-placement: container=(\d+) reader=\d+ placement=preheader reason=admissible",
                log,
            )
            if decision is None:
                sys.exit(f"{case}: no admissible preheader decision for the parameter")
            anchors = {
                match.group(1)
                for match in re.finditer(
                    r"call-result-load: def=\d+ anchor=(\d+) anchor_kind=container", log
                )
            }
            if decision.group(1) not in anchors:
                sys.exit(
                    f"{case}: the parameter's preheader names container {decision.group(1)} while the "
                    f"call result reads back from {sorted(anchors) or 'no container'}"
                )
        elif shape == "one-body":
            # Two readers of one parameter in one block: one load, and it has to be the load both of
            # them read -- a load per reader is what this pin exists to see gone, and a load nobody
            # shares is the shape an anchor moved past a reader leaves behind.
            if len(loads) != 1 or blocks[0] == "Entry":
                sys.exit(f"{case}: expected one reader load outside Entry, found {len(loads)} in {blocks}")
            if is_preheader(body, blocks[0]):
                sys.exit(f"{case}: reader load in block {blocks[0]} looks like a preheader")
            uses = load_use_count(body, loads[0][2])
            if uses < 2:
                sys.exit(f"{case}: the load has {uses} use(s): it serves one reader, not the body")
        elif shape == "cleanup-entry-reuse":
            # The parameter's fallback prologue load runs before the entry dispatch, so it already
            # dominates every cleanup body the cancel arm enters. The cleanup readers name that
            # load; a second load in the cancel target is the duplicate this pin exists to see gone,
            # and a `param-cleanup-load` line would report a load that is not there.
            if len(loads) != 1 or blocks[0] != "Entry":
                sys.exit(f"{case}: expected one prologue load in Entry, found {len(loads)} in {blocks}")
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            duplicates = [block for block in blocks if block in targets]
            if duplicates:
                sys.exit(
                    f"{case}: a cleanup load was laid down although the prologue load dominates "
                    f"the cancel targets {sorted(targets)}: {duplicates}"
                )
            events = list(CLEANUP_EVENT.finditer(pins.text(case)))
            if events:
                sys.exit(
                    f"{case}: param-cleanup-load reports a load for a cleanup reader that should "
                    f"reuse the prologue load: {events[0].group(0)}"
                )
        elif shape == "cleanup-entry":
            events = list(CLEANUP_EVENT.finditer(pins.text(case)))
            if not events:
                sys.exit(f"{case}: no param-cleanup-load event in the compile log")
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            cleanup_loads = [(block, line) for _, block, line, _ in loads if block in targets]
            cleanup_blocks = [block for block, _ in cleanup_loads]
            if len(cleanup_blocks) != len(events):
                sys.exit(
                    f"{case}: {len(events)} cleanup load event(s) but {len(cleanup_blocks)} "
                    f"parameter load(s) in cancel targets {sorted(targets)}: blocks={blocks}"
                )
            if len(set(cleanup_blocks)) != len(cleanup_blocks):
                sys.exit(f"{case}: more than one cleanup load in a body entry: {cleanup_blocks}")
            if "Entry" in cleanup_blocks:
                sys.exit(f"{case}: a cleanup load stayed in Entry: {cleanup_blocks}")
            for event in events:
                if int(event.group(4)) < 1:
                    sys.exit(f"{case}: a cleanup load has no reader: {event.group(0)}")
        elif shape == "cleanup-entry-multi":
            # One cleanup body reading several parameters carries one load per parameter, all
            # spliced in front of the same first member: one entry point, N loads.
            events = list(CLEANUP_EVENT.finditer(pins.text(case)))
            if len(events) != params:
                sys.exit(f"{case}: {len(events)} cleanup load event(s) for {params} parameter(s)")
            if len({event.group(2) for event in events}) != params:
                sys.exit(f"{case}: the cleanup events do not name {params} distinct parameters")
            entries = {(event.group(1), event.group(3)) for event in events}
            if len(entries) != 1:
                sys.exit(
                    f"{case}: the cleanup events do not share one body entry "
                    f"(body_id, first_inst): {sorted(entries)}"
                )
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            by_field: dict[int, list[str]] = {}
            for field, block, _, _ in loads:
                by_field.setdefault(field, []).append(block)
            if set(by_field) != param_fields:
                sys.exit(f"{case}: loads through fields {sorted(by_field)}, expected {sorted(param_fields)}")
            for field, entry_blocks in sorted(by_field.items()):
                in_targets = [block for block in entry_blocks if block in targets]
                if len(in_targets) != 1:
                    sys.exit(
                        f"{case}: field {field} has {len(in_targets)} cleanup loads "
                        f"({in_targets}) in cancel targets {sorted(targets)}: blocks={entry_blocks}"
                    )
            for event in events:
                if int(event.group(4)) < 1:
                    sys.exit(f"{case}: a cleanup load has no reader: {event.group(0)}")
        else:
            if len(loads) != 2 or "Entry" in blocks or len(set(blocks)) != 2:
                sys.exit(f"{case}: expected one load in each side block, found {len(loads)} in {blocks}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
