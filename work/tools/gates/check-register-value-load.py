#!/usr/bin/env python3
"""Check where the lowering places a register value's frame-slot load.

A register value that a suspension separates from one of its reads parks itself in a frame slot at
its definition and is read back through that slot. The load used to sit at every reader, so one
definition cost one load per reader. The placement rule now groups readers by where they run:

  * readers ordered by body-tree dominance share the earliest reader that reaches them: a body's
    members execute in emission order, a single-entry `block`/`inline` body's reader carries into its
    parent when no branch to the block precedes it, and an ancestor-body reader stands before every
    child body on the reader's path. The anchor runs before every member it serves and the count per
    iteration is unchanged;
  * a group whose readers all repeat inside one drive and share an enclosing cycle container moves
    the load to the container's preheader, which runs once per entry instead of once per iteration;
  * readers inside a cancel cleanup share one load at the cleanup's entry when the definition
    dominates the `z_call` site the body was cloned for: the cancel arm enters the body at most once
    per task, so its arms and any loop it holds are served by that one load;
  * a reader inside an `if` arm and a reader it can reach (the join, or whatever follows the arm)
    share one load in front of that branch when some path reads the slot through both groups; two
    arms that each read once and reach nothing else keep one load each, because every path through
    the branch already paid one load and merging them would only lengthen the live range;
  * anything those steps cannot prove keeps one load per reader.

An anchor is only admissible when no suspend point stands between it and every reader it serves: a
drive that resumes at a continuation skips the load, and a reader on that path would then name a load
that never ran. The anchor also has to stay behind the definition's store, so a container that holds
the definition cannot carry the load; the log's `anchor` and `def` are instruction indices, and the
position guard is exactly `anchor` behind `def`.

This gate reads the pre-optimization IR of nine corpus cases plus the `register-value-load` count
lines of their compile logs:

  * two readers of one value in one segment: one same-body load for both;
  * two readers with a `@yield`, and two with a `zcall`, between them: two loads must stay, because
    the resumed drive enters between them;
  * two readers in the two arms of an `if`: two loads must stay, because neither rule covers readers
    of different bodies with no shared container;
  * two readers in a loop body: one preheader load for the drive, not one load per iteration;
  * a value defined inside the loop body and read there: the load must stay behind its own store,
    i.e. at a reader inside the loop, not at the loop's preheader, where the second iteration would
    read the first one's bytes;
  * a value read in a loop-switch case whose other case holds a `zcall`: the call's continuation
    reaches the switch head through the dispatch, so the root proof keeps the load at the reader even
    though the anchor query passes. The case pins the root proof's independent work;
  * a value read in both arms of an `if` inside a cancel cleanup: one load at the cleanup's entry
    (the cancel guard's target block) serves both arms, while the ordinary return path keeps one load
    per arm. The two arms cannot share a body-local anchor, so the entry is the only position that
    turns two loads into one;
  * a value read once inside an `if` arm and once after the join: one load in front of the branch,
    read from both sides of it. The branch is the latest anchor the arm body does not rule out, and
    the case pins the load's block to the one the branch's own terminator ends.

The IR count is the number of loads through the frame field the definition owns. The field is found
structurally -- the frame's field that is stored once and loaded at least once, which is the shape a
value with a slot gives its slot; the program counter is excluded by identity, because a body with
one suspension stores it once too -- and the multiset of those fields' load counts must equal the
`register-value-load` lines' `loads`. Every one of those loads must be read by something: standing
in the right block is not a placement, and a load nobody reads is what a reader re-pointed by
another rewrite leaves behind.

The shape the container rule rejects on its own -- a definition inside a container body with a reader
outside it -- is not constructible for a register value: AIR operands can only name instructions laid
down before them, a body's instructions are contiguous, and a value's scope does not leave its body.
That guard therefore has no corpus case of its own; the loop-body-definition case pins the same side
of it (the definition inside the loop keeps its load inside the loop).

The cleanup proof's refusals are unconstructible for the same kind of reason: a `defer` can only name
instructions in scope that are lexically before it, so a definition inside an arm the site may skip
has to escape through a `block` result, whose own instruction dominates the site; and a definition
after the site cannot be named by a defer registered before it. The gate therefore pins the positive
side (one entry load for the cleanup's arms) and the entry position, not a refusal case.

Usage:
    python3 work/tools/gates/check-register-value-load.py [run-dir]

With no argument the pins are run through the corpus engine; `run-dir` reads an existing run (the
teeth sweep doctors one to show the gate goes red).
"""

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from ir_facts import (  # noqa: E402 (sibling helper)
    cancel_guard_targets,
    field_access,
    load_use_count,
    reachable_blocks,
)
from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)

RUN_ROOT = "work/log/gate-register-value-load"
# case, expected (readers, loads) per register-value-load line, the anchor kinds those lines may name,
# and the expected placement of the frame load. A case with more than one definition names the kinds
# it must stay within; the per-line pin is the (readers, loads) pair, which is what grouping changes.
CASES = (
    ("zfn-register-value-load-body-first", ((2, 1),), {"body_first"}, "reader"),
    ("zfn-register-value-load-yield-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-register-value-load-zcall-between", ((2, 2), (1, 1)), {"def_reader"}, "reader"),
    ("zfn-register-value-load-if-arms", ((2, 2),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-loop-body", ((2, 1),), {"cycle_container"}, "preheader"),
    ("zfn-register-value-load-container-def", ((1, 1),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-root-in-loop", ((1, 1),), {"def_reader"}, "reader"),
    ("zfn-register-value-load-branch-merge", ((2, 1),), {"branch"}, "branch"),
    ("cancel-cleanup-spill-arm-reads", ((4, 3),), {"def_reader"}, "cleanup_arms"),
)
ANCHOR_KINDS = {"def_reader", "continuation", "body_first", "cycle_container", "cleanup_entry", "branch"}
EVENT = re.compile(
    r"register-value-load: def=(\d+) anchor=(\d+) anchor_kind=([a-z_]+) readers=(\d+) loads=(\d+)"
)
BLOCK = re.compile(r"^([A-Za-z_][-A-Za-z0-9_.$]*):")
BRANCH_TARGET = re.compile(r"\blabel %([A-Za-z_][-A-Za-z0-9_.$]*)")


def function_body(ir: str, symbol: str) -> str | None:
    match = re.search(r"^define [^\n]*@" + re.escape(symbol) + r"\([^\n]*\{$", ir, re.M)
    if match is None:
        return None
    end = ir.find("\n}\n", match.end())
    if end < 0:
        sys.exit(f"the body of {symbol} never closes: the IR is truncated")
    return ir[match.end():end]


def load_result_is_read(body: str, result: str) -> bool:
    """Whether some other instruction in the body names the value this load defines."""
    pattern = r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])"
    return len(re.findall(pattern, body)) > 1


def block_bounds(lines: list[str]) -> dict[str, tuple[int, int]]:
    starts: list[tuple[str, int]] = []
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            starts.append((label.group(1), index))
    bounds: dict[str, tuple[int, int]] = {}
    for position, (name, start) in enumerate(starts):
        end = starts[position + 1][1] if position + 1 < len(starts) else len(lines)
        bounds[name] = (start, end)
    return bounds


def block_of_line(lines: list[str], line_index: int) -> str:
    block = "?"
    for index, line in enumerate(lines):
        label = BLOCK.match(line)
        if label is not None:
            block = label.group(1)
        if index == line_index:
            return block
    return block


def back_edge_targets(body: str) -> set[str]:
    """The blocks some later block branches back to: a loop's head."""
    lines = body.splitlines()
    bounds = block_bounds(lines)
    targets: set[str] = set()
    for name, (start, end) in bounds.items():
        for line in lines[start:end]:
            if re.search(r"\bbr\b", line) is None:
                continue
            for target in BRANCH_TARGET.findall(line):
                if target in bounds and bounds[target][0] < start:
                    targets.add(target)
    return targets


def is_preheader(body: str, block: str) -> bool:
    """Whether the block branches into a loop head: the load runs once per entry, not per iteration."""
    lines = body.splitlines()
    bounds = block_bounds(lines)
    if block not in bounds:
        return False
    start, end = bounds[block]
    heads = back_edge_targets(body)
    for line in lines[start:end]:
        if re.search(r"\bbr\b", line) is None:
            continue
        if heads & set(BRANCH_TARGET.findall(line)):
            return True
    return False


def main(argv: list[str]) -> int:
    if len(argv) > 1:
        sys.exit("usage: check-register-value-load.py [run-dir]")
    if argv:
        run_dir = Path(argv[0])
        if not run_dir.is_dir():
            sys.exit(f"{run_dir}: not a run directory")
    else:
        pins = run_pins(tuple(case for case, _, _, _ in CASES), RUN_ROOT, extra_env={"ZIG_CO_IR": "pre"})
        pins.require_pass()
        run_dir = pins.run_dir
    for case, expected, anchor_kinds, placement in CASES:
        ir_path = run_dir / f"t_{case}.pre.ll"
        if not ir_path.is_file():
            sys.exit(f"missing {ir_path}: the engine kept no module for {case}")
        log_path = run_dir / f"t_{case}.c.log"
        if not log_path.is_file():
            sys.exit(f"missing {log_path}: the engine kept no compile log for {case}")
        ir = ir_path.read_text(errors="replace")
        log = log_path.read_text(errors="replace")
        symbol = f"{case}.worker"
        body = function_body(ir, symbol)
        if body is None:
            sys.exit(f"missing the {symbol} definition in {ir_path}: the case shape changed")

        events = list(EVENT.finditer(log))
        if len(events) != len(expected):
            sys.exit(
                f"{case}: {len(events)} register-value-load line(s), expected {len(expected)}: "
                "a definition stopped taking a slot, or a helper zfn started spilling"
            )
        got = sorted((int(event.group(4)), int(event.group(5))) for event in events)
        if got != sorted(expected):
            sys.exit(f"{case}: frame-slot load (readers, loads) lines {got}, expected {sorted(expected)}")
        for event in events:
            kind = event.group(3)
            if kind not in ANCHOR_KINDS:
                sys.exit(f"{case}: {event.group(0)}: `{kind}` is not in the anchor-kind closed set")
            if kind not in anchor_kinds:
                sys.exit(f"{case}: anchor_kind={kind}, expected one of {sorted(anchor_kinds)}: {event.group(0)}")
            readers, loads = int(event.group(4)), int(event.group(5))
            if loads < 1 or loads > readers:
                sys.exit(f"{case}: {event.group(0)}: loads must be between 1 and readers")
            # The position guard, in the one coordinate both fields are printed in: a definition laid
            # down after its anchor has not written the slot yet when the load runs. For a container
            # anchor this is exactly "the definition is outside the container", because a container's
            # index precedes every instruction of its body.
            if int(event.group(2)) <= int(event.group(1)):
                sys.exit(
                    f"{case}: {event.group(0)}: the anchor is not behind the definition's store, so the "
                    "load can read a slot the definition has not filled yet"
                )

        fields = field_access(body)
        candidates = {
            field: access for field, access in fields.items() if len(access[0]) == 1 and len(access[1]) > 0
        }
        if len(candidates) != len(expected):
            sys.exit(
                f"{case}: {len(candidates)} frame field(s) are stored once and loaded, expected "
                f"{len(expected)}: {sorted(candidates)}: every frame-slot load line needs exactly one slot"
            )
        counts = sorted(len(access[1]) for access in candidates.values())
        if counts != sorted(loads for _, loads in expected):
            sys.exit(
                f"{case}: the IR loads the spill slot(s) {counts} time(s), the log says "
                f"{sorted(loads for _, loads in expected)}: the count line and the body disagree"
            )
        for field in sorted(candidates):
            stores, loads = candidates[field]
            for result, _ in loads:
                if not load_result_is_read(body, result):
                    sys.exit(
                        f"{case}: {result} in field {field}: the load is read by nothing, so the reader "
                        "it was hung for was re-pointed by an earlier rewrite"
                    )
        loads_of_first = sorted(candidates)[0]
        blocks = sorted(
            {block_of_line(body.splitlines(), line_index) for _, line_index in fields[loads_of_first][1]}
        )
        preheader = is_preheader(body, blocks[0]) if len(blocks) == 1 else False
        shape = ",".join(f"{field}:{len(candidates[field][1])}" for field in sorted(candidates))
        print(f"{case}: slot_loads={shape} blocks={','.join(blocks)} anchor_kinds={sorted(anchor_kinds)}")
        if placement == "preheader" and not preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is not a loop preheader")
        if placement == "reader" and preheader:
            sys.exit(f"{case}: the load in block {blocks[0]} is a loop preheader, expected a reader position")
        if placement == "branch":
            # One reader inside an `if` arm and one behind the join. The arm body is not
            # single-entry, so the arm reader does not dominate the join reader and the two open
            # groups of their own; the branch instruction in front of both arms is the anchor they
            # share. The load has to stand in the block the branch itself ends, and its readers have
            # to be on both sides of it: an arm reader and a reader behind the join.
            if len(candidates) != 1:
                sys.exit(f"{case}: the branch case stores one slot, found {len(candidates)}")
            loads = candidates[sorted(candidates)[0]][1]
            if len(loads) != 1:
                sys.exit(f"{case}: {len(loads)} loads for one slot, expected one at the branch")
            result, line = loads[0]
            lines = body.splitlines()
            start, end = block_bounds(lines)[block_of_line(lines, line)]
            terminator = ""
            for entry in reversed(lines[start:end]):
                if entry.strip():
                    terminator = entry.strip()
                    break
            targets = set(BRANCH_TARGET.findall(terminator))
            if not terminator.startswith("br i1") or not targets:
                sys.exit(
                    f"{case}: {result} stands in front of `{terminator[:60]}`, not of a conditional "
                    "branch: the anchor moved off the branch"
                )
            consumer_blocks = {
                block_of_line(lines, consumer)
                for consumer in range(len(lines))
                if re.search(r"(?<![-A-Za-z$._0-9])" + re.escape(result) + r"(?![-A-Za-z$._0-9])", lines[consumer])
                and consumer != line
            }
            if len(consumer_blocks) < 2:
                sys.exit(
                    f"{case}: {result} is read in {sorted(consumer_blocks)}, so the branch no longer "
                    "serves readers on both sides of it"
                )
            if not (consumer_blocks & targets):
                sys.exit(
                    f"{case}: {result} is read only in {sorted(consumer_blocks)}, none of them a "
                    f"target of the branch ({sorted(targets)}): the load is not in front of the branch"
                )
        if placement == "cleanup_arms":
            # The value is read in both arms of an `if` inside a cancel cleanup. The arms cannot
            # share a body-local anchor, so one load serving both has to ride at the cleanup entry,
            # which the cancel guard's target block names: outside that block -- inside an arm, or
            # inside a loop the cleanup runs -- is the per-reader fallback the pin exists to see
            # gone.
            lines = body.splitlines()
            targets = cancel_guard_targets(body)
            if not targets:
                sys.exit(f"{case}: no cancel guard target in the IR")
            inside: set[str] = set()
            for target in targets:
                inside |= reachable_blocks(lines, target)
            for field in sorted(candidates):
                found = [
                    (result, line)
                    for result, line in candidates[field][1]
                    if block_of_line(lines, line) in inside
                ]
                if len(found) != 1:
                    sys.exit(
                        f"{case}: field {field} carries {len(found)} load(s) inside the cleanup body, "
                        f"expected one at its entry: {[(block_of_line(lines, line), line) for _, line in found]}"
                    )
                result, line = found[0]
                block = block_of_line(lines, line)
                if block not in targets:
                    sys.exit(
                        f"{case}: field {field}'s cleanup load stands in {block}, not at the cleanup "
                        f"entry {sorted(targets)}"
                    )
                if load_use_count(body, lines[line]) < 2:
                    sys.exit(
                        f"{case}: {result} at the cleanup entry serves one reader, so the two arms "
                        "no longer share it"
                    )
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
