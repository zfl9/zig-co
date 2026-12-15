#!/usr/bin/env python3
"""Check that a lowered zfn keeps the branch hints of the source it was lowered from.

`@branchHint` is not a runtime value: `Air.CondBr` and `Air.SwitchBr` carry the hint per prong, and
the pass rewrites a `cond_br` into `z_cond_br` compare links and a `switch_br` into a `z_switch_br`
whose cases name the case-body labels directly. A hint dropped during either rewrite changes
nothing a test can observe -- the same arms run, the same values come back -- so only the
pre-optimization IR shows it: with the hint dropped, the ordinary counterpart's branch carries `!prof`
branch_weights and the lowered one carries none for that edge.

The case (`tests/zfn-branch-hint.zig`) holds one ordinary and one lowered shape for each source form
the pass rewrites: an `if` (`Air.CondBr`), a user `switch` (`Air.SwitchBr` with items, a multi-item
case and a range case), a cold switch case together with a cold range case, an eleven-case `switch`
whose last case and else prong land in the second packed hint bag, and a loop switch whose head
re-dispatches through `continue :sw`.
Both sides are asserted. The ordinary side is the positive control: it proves the frontend still attaches the hint, so
a parse that silently finds nothing cannot read as success. The lowered side is the subject. The
loop switch reuses `ordinary_switch`'s case list and hints; its own ordinary counterpart
(`ordinary_loop_switch`)
is the runtime value control, because the backend's loop-switch lowering uses a jump table and does
not carry the case weights.

A `cold` prong is not a weight on an ordinary `cond_br`: it is an `llvm.assume` carrying the
`cold` callsite attribute (the group text is `{ cold }`), so the gate counts that call too. The
attribute is block-scoped because the call sits in the destination block, so only a prong whose
destination block the rewrite creates solely for it can carry the marker: a `z_switch_br` names the
case or else body label, and the marker is consumed when that label opens its block. The gate also
asserts that every cold marker's block is a dispatch target -- a switch case/default, or the
range-test chain's `br i1` destination -- so a marker left on a jump pad would fail even though
the case still runs. The cold switch pair holds both target families so neither half of that set
can be dropped silently: the item prong is a switch case, the range prong a destination of the
range test the switch's else block starts.
A flattened `z_cond_br` targets a `z_label`; the backend records the cold target and emits the
marker when `airZLabel` opens that block, and the emitter only attaches `.cold` to per-occurrence
child bodies, so the marker never lands on a shared block. The gate therefore asserts the same
thing for both forms -- one cold marker and no weights -- while a label the emitter refuses to
mark (the no-cleanup cancel arm's shared `done_label`) keeps the direction as `.unlikely`'s
weight. An implementation that either drops the hint or copies the marker onto a shared block
fails here.

Every lowered switch pair also pins its instruction count: one entry dispatch plus one switch per
source switch. A compare chain, a second dispatch per `continue`, or a lost entry switch changes
the count even when the weights happen to match.

This gate reads a non-fuzz module. Under `-ffuzz` the same flattened branches also carry the
source coverage points as PC-table block addresses, and `z_switch_br` carries none just as
upstream `switch_br` does; `work/gates/check-zfn-coverage.py` pins that side.

A `try` is the same edge read from the other side: the ordinary backend's `lowerTry` tests `is_err`
(then = the error path), while the pass's lowered form tests `is_non_err` (then = the
continuation), so the ordinary counterpart's {1, 2000} appears as {2000, 1} and the error side weighs 1 in
both. The pairs `ordinary_try`/`hinted_try`, the by-reference payload pair and the cold pair pin
that inversion; the cold pair adds the label-marker rule (a lowered cold arm marks its child body's
label). Two prongs that both ask for cold pin the collapse rule -- `condBrHint` gives the then
prong the say -- on both the ordinary and the flattened form.

The payload read is the other half of a try. Before the try's branch is the wrong place for it:
there the read also runs on the error arm, which has no consumer for the value, while the
continuation -- where every consumer stands -- is dominated just as well by the read at its head.
The scalar and by-reference payload pairs assert that the read's address and every use of it stand
on the success arm, never before the branch and never in the error arm. The check anchors on
structure -- the union comes from the callee's `sret` pointer, the payload is field 0 of it, and
the success arm follows from the error test's predicate -- so a shape change is reported instead of
silently passing.

Blind spots, by construction:
  * it reads one case, so a lowering path only another program reaches is not covered;
  * the loop switch's own ordinary counterpart is not the IR reference: the backend's loop-switch path uses a
    jump table and does not carry the case weights, so the gate compares the lowered loop switch to
    `ordinary_switch`, whose case list and hints it reuses;
  * it asserts the presence or absence of the cold marker, not how the optimizer later places the
    block;
  * a wide switch's second hint bag is covered for items and the else prong, not for ranges (a
    range case's hint travels on the backend's own range-test branch);
  * the try placement check keys on the `sret` operand and the field-0 pointer, so a case that
    returns the union by value, or copies the payload through another address, is reported as a
    shape change rather than analyzed.

Usage:
    python3 work/gates/check-branch-hint.py
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import TMP_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zfn-branch-hint"
RUN_ROOT = "work/tmp/scratch/gate-branch-hints"
# The IR belongs to the evidence of a run, so it lives in this tool's private scratch root, at a
# fixed name: the engine takes the path as a compiler flag before the run directory exists. A hand
# tool keeps its evidence in scratch, not in `work/log` -- that tree holds the declared gates' runs.
IR_PATH = TMP_ROOT / "scratch" / "gate-branch-hints" / "ir.ll"

FUNCTION = re.compile(r"^define [^\n]*@zfn-branch-hint\.([A-Za-z_0-9]+)\(", re.M)
WEIGHTS = re.compile(r'^!(\d+) = !\{!"branch_weights"([^}]*)\}$', re.M)
COND_PROF = re.compile(r"^\s*br i1 .*? !prof !(\d+)", re.M)
# A multi-line `switch` carries its metadata on the closing bracket line.
SWITCH_PROF = re.compile(r"^\s*\], !prof !(\d+)", re.M)
# The backend prints a cold prong as an assume carrying the `cold` callsite attribute. The
# attribute group is printed once at module level, so a marker is a `#N` reference in the body
# plus the group text at the end; `.cold` emits no branch weights, so this call is its only trace.
COLD_BUNDLE = '[ "cold"() ]'
COLD_ATTR_GROUP = re.compile(r"^attributes #(\d+) = \{([^}]*)\}", re.M)
ASSUME = re.compile(r"call void @llvm\.assume\(i1 true\)(?: #(\d+))?")


def function_bodies(ir: str) -> dict[str, str]:
    bodies: dict[str, str] = {}
    for match in FUNCTION.finditer(ir):
        end = ir.find("\n}\n", match.end())
        if end < 0:
            sys.exit(f"function {match.group(1)} never closes: the IR is truncated")
        bodies[match.group(1)] = ir[match.end() : end]
    return bodies


def branch_weights(ir: str) -> dict[int, list[int]]:
    """Map each `branch_weights` metadata id to its integer weights, in IR order."""
    weights: dict[int, list[int]] = {}
    for match in WEIGHTS.finditer(ir):
        values = [int(value) for value in re.findall(r"i32 (-?\d+)", match.group(2))]
        if not values:
            sys.exit(f"branch_weights metadata !{match.group(1)} holds no i32 values: {match.group(0)}")
        weights[int(match.group(1))] = values
    if not weights:
        sys.exit("the IR holds no branch_weights metadata at all: the pin no longer exercises a hint")
    return weights


def edges(
    name: str,
    body: str,
    metadata: dict[int, list[int]],
) -> tuple[list[list[int] | None], list[list[int] | None]]:
    """Read one function's hinted edges in IR order: conditional branches, then switches."""
    conds = [metadata.get(int(m.group(1))) for m in COND_PROF.finditer(body)]
    switches = [metadata.get(int(m.group(1))) for m in SWITCH_PROF.finditer(body)]
    print(f"{name}: cond={conds} switch={switches}")
    return conds, switches


def attribute_groups(ir: str) -> dict[int, str]:
    """Map each printed attribute group to its body text."""
    return {int(match.group(1)): match.group(2) for match in COLD_ATTR_GROUP.finditer(ir)}


def cold_marker_blocks(
    name: str,
    body: str,
    groups: dict[int, str],
) -> tuple[int, set[str]]:
    """Count one function's cold markers and name the blocks that carry them."""
    blocks = block_lines(body)
    markers: set[str] = set()
    count = 0
    for index, line in enumerate(body.splitlines()):
        for match in ASSUME.finditer(line):
            group = match.group(1)
            if group is not None and re.search(r"\bcold\b", groups.get(int(group), "")):
                count += 1
                markers.add(blocks[index])
    print(f"{name}: cold={count} blocks={sorted(markers)}")
    return count, markers


def cold_markers(name: str, body: str, groups: dict[int, str]) -> int:
    """Count the cold markers in one function's body."""
    count, _ = cold_marker_blocks(name, body, groups)
    return count


SWITCH_HEAD = re.compile(r"^\s*switch .* label %([\w.$]+) \[$", re.M)
SWITCH_CASE_TARGET = re.compile(r"^\s*i\d+\s+[^,]+,\s+label %([\w.$]+)", re.M)
COND_BR_TARGET = re.compile(r"^\s*br i1 .*?, label %([\w.$]+), label %([\w.$]+)", re.M)


def switch_count(body: str) -> int:
    """Count the LLVM switch instructions in one function body."""
    return len(re.findall(r"^\s*switch ", body, re.M))


def switch_targets(body: str) -> set[str]:
    """Collect the labels a switch dispatch can enter: case entries and the range-test chain.

    A range case does not go through a `switch` case entry: `lowerSwitchDispatch` tests it with
    `br i1` from the switch's else block, and chains further range cases through that branch's
    false arm. Only the conditionals in that chain are dispatch targets; an unrelated conditional
    branch elsewhere in the function (an `if` arm, a jump pad reached by a condition) is not, and
    accepting every `br i1` destination would let a marker that moved onto such a block pass.
    """
    lines = body.splitlines()
    blocks = block_lines(body)
    # The conditional terminator of each block, in body order.
    conditionals: dict[str, tuple[str, str]] = {}
    for branch in COND_BR_TARGET.finditer(body):
        index = body[: branch.start()].count("\n")
        conditionals[blocks[index]] = branch.groups()

    targets: set[str] = set()
    index = 0
    while index < len(lines):
        head = SWITCH_HEAD.match(lines[index])
        if head is None:
            index += 1
            continue
        default = head.group(1)
        targets.add(default)
        index += 1
        while index < len(lines) and not lines[index].strip().startswith("]"):
            case = SWITCH_CASE_TARGET.match(lines[index])
            if case is not None:
                targets.add(case.group(1))
            index += 1
        index += 1
        # The range chain starts in the switch's else block; the true arm is the range case body
        # and the false arm is the next range test (or the true else prong).
        block = default
        seen: set[str] = set()
        while block in conditionals and block not in seen:
            seen.add(block)
            then, else_ = conditionals[block]
            targets.update((then, else_))
            block = else_
    return targets


def switch_cold_markers(name: str, body: str, groups: dict[int, str]) -> int:
    """Assert every cold marker stands in a dispatch-target block, and count them.

    A direct `z_switch_br` names the case or else body label, so the marker is consumed at that
    block. A marker in any other block would mean the rewrite still routes the prong through a
    separate pad, or that the assume landed before the label the switch names. A range prong's
    block is entered from the range test rather than from a switch case, which is why the target
    set follows the dispatch's range-test chain; the case keeps one cold prong of each family.
    """
    count, markers = cold_marker_blocks(name, body, groups)
    targets = switch_targets(body)
    if not targets:
        sys.exit(f"{name}: no switch carries the cold marker: the shape changed")
    stray = markers - targets
    if stray:
        sys.exit(
            f"{name}: cold marker in {sorted(stray)}, not a switch target "
            f"{sorted(targets)}: the marker moved off the dispatch target"
        )
    return count


# The fallible callee writes its error union through an `sret` pointer; that pointer is the try's
# operand, and every read of the payload is a `getelementptr` into field 0 of that same union.
SRET_POINTER = re.compile(r"@zfn-branch-hint\.ordinary_fallible(?:_aggregate)?\(ptr sret\([^)]*\) (%\w+)")
PAYLOAD_GEP = re.compile(r"^\s*(%\w+) = getelementptr inbounds .+?, ptr (%\w+), i32 0, i32 0\b", re.M)
# The try's own test: `is_err` on the ordinary path, `is_non_err` on the lowered one. Both compare
# the 16-bit error code with zero, and the predicate names which prong is the error arm.
ERROR_TEST = re.compile(r"^\s*(%\w+) = icmp (eq|ne) i16 ", re.M)
COND_BRANCH = re.compile(r"^\s*br i1 (%\w+), label %([\w.$]+), label %([\w.$]+)", re.M)
LABEL = re.compile(r"^([A-Za-z$._][\w.$]*):")


def block_lines(body: str) -> dict[int, str]:
    """The label each line of one function body belongs to."""
    blocks: dict[int, str] = {}
    current = "Entry"
    for index, line in enumerate(body.splitlines()):
        match = LABEL.match(line)
        if match:
            current = match.group(1)
        blocks[index] = current
    return blocks


def try_payload_placement(name: str, body: str) -> None:
    """Assert that a try's payload read stands on the success arm of its own branch.

    The AIR `unwrap_errunion_payload` is the read the error arm never needs. It is anchored by
    structure rather than by line number: the operand is the union the fallible callee writes
    (`sret`), the payload is field 0 of that union, and the success arm follows from the error
    test's predicate (`eq` on `is_non_err` keeps it on the then side, `ne` on `is_err` on the else
    side). Every use of the payload pointer is checked, so a read that stayed behind while its
    address moved is caught too.
    """
    lines = body.splitlines()
    blocks = block_lines(body)
    sret = SRET_POINTER.search(body)
    if sret is None:
        sys.exit(f"{name}: no sret call to the fallible callee: the shape changed")
    operand = sret.group(1)
    payload_geps = [match for match in PAYLOAD_GEP.finditer(body) if match.group(2) == operand]
    if len(payload_geps) != 1:
        sys.exit(f"{name}: {len(payload_geps)} payload pointers for operand {operand}, want 1")
    payload_gep = payload_geps[0]
    payload_register = payload_gep.group(1)
    payload_line = body[: payload_gep.start()].count("\n")

    tests = ERROR_TEST.findall(body)
    if len(tests) != 1:
        sys.exit(f"{name}: {len(tests)} error tests, want 1: the try branch is not identifiable")
    cond, predicate = tests[0]
    branch = None
    for candidate in COND_BRANCH.finditer(body):
        if candidate.group(1) == cond:
            branch = candidate
            break
    if branch is None:
        sys.exit(f"{name}: the error test {cond} feeds no conditional branch: the shape changed")
    then_label, else_label = branch.group(2), branch.group(3)
    success = then_label if predicate == "eq" else else_label
    error = else_label if predicate == "eq" else then_label
    branch_line = body[: branch.start()].count("\n")

    definition: set[str] = set()
    users: set[str] = set()
    for index, line in enumerate(lines):
        if index == payload_line:
            definition.add(blocks[index])
        elif re.search(re.escape(payload_register) + r"\b", line):
            users.add(blocks[index])
    print(
        f"{name}: try_branch={blocks[branch_line]} success={success} error={error} "
        f"payload={sorted(definition)} users={sorted(users)}"
    )

    faults: list[str] = []
    if definition != {success}:
        faults.append(
            f"{name}: the payload pointer is computed in {sorted(definition)}, want only the "
            f"success arm {success}: the error arm must not read the payload"
        )
    if users != {success}:
        faults.append(
            f"{name}: the payload is read in {sorted(users)}, want only the success arm {success}: "
            f"a read before the branch or in {error} pays on the error path"
        )
    if faults:
        sys.exit("; ".join(faults))


def main() -> int:
    # The IR is written by a flag the engine passes through, so the run has to succeed before the
    # file exists at all.
    IR_PATH.parent.mkdir(parents=True, exist_ok=True)
    pins = run_pins((CASE,), RUN_ROOT, extra_flags=f"--verbose-llvm-ir={IR_PATH}")
    pins.require_pass()
    if not IR_PATH.is_file():
        sys.exit(f"the IR was not written to {IR_PATH}: is --verbose-llvm-ir still honored?")
    ir = IR_PATH.read_text(errors="replace")
    bodies = function_bodies(ir)
    expected = (
        "ordinary_if",
        "hinted_if",
        "ordinary_cold_if",
        "hinted_cold_if",
        "ordinary_both_cold_if",
        "hinted_both_cold_if",
        "ordinary_try",
        "hinted_try",
        "ordinary_try_cold",
        "hinted_try_cold",
        "ordinary_try_aggregate",
        "hinted_try_aggregate",
        "ordinary_switch",
        "hinted_switch",
        "ordinary_cold_switch",
        "hinted_cold_switch",
        "ordinary_loop_switch",
        "hinted_loop_switch",
        "ordinary_wide_switch",
        "hinted_wide_switch",
    )
    missing = [name for name in expected if name not in bodies]
    if missing:
        sys.exit(f"missing functions {missing} in {IR_PATH}: the case shape changed (found {sorted(bodies)})")
    metadata = branch_weights(ir)
    groups = attribute_groups(ir)
    if COLD_BUNDLE in ir:
        sys.exit("the IR still carries a cold operand bundle: the writer kept the old encoding")

    ordinary_if_edges = edges("ordinary_if", bodies["ordinary_if"], metadata)
    hinted_if_edges = edges("hinted_if", bodies["hinted_if"], metadata)
    ordinary_cold_if_edges = edges("ordinary_cold_if", bodies["ordinary_cold_if"], metadata)
    hinted_cold_if_edges = edges("hinted_cold_if", bodies["hinted_cold_if"], metadata)
    ordinary_both_cold_edges = edges("ordinary_both_cold_if", bodies["ordinary_both_cold_if"], metadata)
    hinted_both_cold_edges = edges("hinted_both_cold_if", bodies["hinted_both_cold_if"], metadata)
    ordinary_try_edges = edges("ordinary_try", bodies["ordinary_try"], metadata)
    hinted_try_edges = edges("hinted_try", bodies["hinted_try"], metadata)
    ordinary_try_cold_edges = edges("ordinary_try_cold", bodies["ordinary_try_cold"], metadata)
    hinted_try_cold_edges = edges("hinted_try_cold", bodies["hinted_try_cold"], metadata)
    ordinary_try_aggregate_edges = edges("ordinary_try_aggregate", bodies["ordinary_try_aggregate"], metadata)
    hinted_try_aggregate_edges = edges("hinted_try_aggregate", bodies["hinted_try_aggregate"], metadata)
    ordinary_switch_edges = edges("ordinary_switch", bodies["ordinary_switch"], metadata)
    hinted_switch_edges = edges("hinted_switch", bodies["hinted_switch"], metadata)
    ordinary_cold_switch_edges = edges("ordinary_cold_switch", bodies["ordinary_cold_switch"], metadata)
    hinted_cold_switch_edges = edges("hinted_cold_switch", bodies["hinted_cold_switch"], metadata)
    hinted_loop_edges = edges("hinted_loop_switch", bodies["hinted_loop_switch"], metadata)
    ordinary_wide_edges = edges("ordinary_wide_switch", bodies["ordinary_wide_switch"], metadata)
    hinted_wide_edges = edges("hinted_wide_switch", bodies["hinted_wide_switch"], metadata)
    ordinary_cold_if_cold = cold_markers("ordinary_cold_if", bodies["ordinary_cold_if"], groups)
    hinted_cold_if_cold = cold_markers("hinted_cold_if", bodies["hinted_cold_if"], groups)
    ordinary_both_cold_cold = cold_markers("ordinary_both_cold_if", bodies["ordinary_both_cold_if"], groups)
    hinted_both_cold_cold = cold_markers("hinted_both_cold_if", bodies["hinted_both_cold_if"], groups)
    ordinary_try_cold_cold = cold_markers("ordinary_try_cold", bodies["ordinary_try_cold"], groups)
    hinted_try_cold_cold = cold_markers("hinted_try_cold", bodies["hinted_try_cold"], groups)
    ordinary_cold_switch_cold = switch_cold_markers("ordinary_cold_switch", bodies["ordinary_cold_switch"], groups)
    hinted_cold_switch_cold = switch_cold_markers("hinted_cold_switch", bodies["hinted_cold_switch"], groups)
    ordinary_wide_cold = switch_cold_markers("ordinary_wide_switch", bodies["ordinary_wide_switch"], groups)
    hinted_wide_cold = switch_cold_markers("hinted_wide_switch", bodies["hinted_wide_switch"], groups)

    faults: list[str] = []
    # Positive controls: the frontend still attaches the hints to the ordinary counterparts.
    # Without these pairs, a source form that no longer produces a hint would make the comparison
    # below trivially true.
    # `unlikely` on the true prong asks for weights {1, 2000}. The switch weights its `likely`
    # else prong at 2000 and its unhinted case at 1000, and both items of the hinted case at 1; the
    # range case is tested in the else block, and `unlikely` on it asks for {1, 2000} again.
    if ordinary_if_edges != ([[1, 2000]], []):
        faults.append(f"ordinary_if: edges {ordinary_if_edges}, want ([[1, 2000]], []): the frontend dropped the hint")
    plain_switch_conds, plain_switch_switches = ordinary_switch_edges
    if plain_switch_conds != [[1, 2000]]:
        faults.append(f"ordinary_switch: range-test weights {plain_switch_conds}, want [[1, 2000]]")
    if len(plain_switch_switches) != 1 or sorted(plain_switch_switches[0] or []) != [1, 1, 1000, 2000]:
        faults.append(f"ordinary_switch: switch weights {plain_switch_switches}, want one [1, 1, 1000, 2000]")

    # The subject: each lowered shape carries exactly its ordinary counterpart's edges, in the same order.
    # Weights, the case order the switch hands the backend, and the range test all count: a hint
    # dropped anywhere makes the two functions disagree.
    if hinted_if_edges != ordinary_if_edges:
        faults.append(f"hinted_if: edges {hinted_if_edges}, want the ordinary counterpart's {ordinary_if_edges}")
    if hinted_switch_edges != ordinary_switch_edges:
        faults.append(f"hinted_switch: edges {hinted_switch_edges}, want the ordinary counterpart's {ordinary_switch_edges}")
    if hinted_loop_edges != ordinary_switch_edges:
        faults.append(
            f"hinted_loop_switch: edges {hinted_loop_edges}, want ordinary_switch's {ordinary_switch_edges}: "
            "the loop switch head lost a case or else hint"
        )

    # The wide switch has eleven cases and an else prong, so the eleventh case and the else prong
    # live in the second hint bag: case 10 asks for `likely` (2000), the else prong for `cold`
    # (1000, the same weight as `none`, which is why the cold marker count below carries it).
    wide_weights = [1000, 1] + [1000] * 9 + [2000]
    if ordinary_wide_edges[0] != []:
        faults.append(f"ordinary_wide_switch: cond edges {ordinary_wide_edges[0]}, want none")
    if ordinary_wide_edges[1] != [wide_weights]:
        faults.append(
            f"ordinary_wide_switch: switch weights {ordinary_wide_edges[1]}, want one {wide_weights}: "
            "the second hint bag was written or read wrong"
        )
    if hinted_wide_edges != ordinary_wide_edges:
        faults.append(f"hinted_wide_switch: edges {hinted_wide_edges}, want the ordinary counterpart's {ordinary_wide_edges}")

    # A cold switch case and a cold range case: cold is a block marker, not a weight, so neither
    # form carries `!prof` on the switch. Only the marker count and each marker's block distinguish
    # the prongs, and the lowered switch must keep both on the case body labels it names.
    if ordinary_cold_switch_edges != ([], []):
        faults.append(f"ordinary_cold_switch: edges {ordinary_cold_switch_edges}, want ([], []): cold is a block marker")
    if hinted_cold_switch_edges != ordinary_cold_switch_edges:
        faults.append(f"hinted_cold_switch: edges {hinted_cold_switch_edges}, want the ordinary counterpart's {ordinary_cold_switch_edges}")
    if ordinary_cold_switch_cold != 2:
        faults.append(f"ordinary_cold_switch: {ordinary_cold_switch_cold} cold markers, want 2 (item and range)")
    if hinted_cold_switch_cold != 2:
        faults.append(
            f"hinted_cold_switch: {hinted_cold_switch_cold} cold markers, want 2 (item and range) on the "
            "case body labels the z switch names"
        )

    # Every lowered zfn has one entry dispatch plus one switch per source switch. A compare chain,
    # a second dispatch per source switch, or a lost entry switch changes these counts.
    switch_counts = {
        "ordinary_switch": 1,
        "hinted_switch": 2,
        "ordinary_cold_switch": 1,
        "hinted_cold_switch": 2,
        "ordinary_wide_switch": 1,
        "hinted_wide_switch": 2,
        "hinted_loop_switch": 2,
    }
    for name, want in switch_counts.items():
        got = switch_count(bodies[name])
        if got != want:
            faults.append(f"{name}: {got} switch instructions, want {want}: the dispatch shape changed")

    # Cold is a block marker on both forms. The ordinary `if` creates the arm block; the lowered
    # `if` records the target label and marks the child body's entry, so both carry one marker and
    # no weights. The ordinary form is the positive control for the marker.
    if ordinary_cold_if_edges != ([], []):
        faults.append(
            f"ordinary_cold_if: edges {ordinary_cold_if_edges}, want ([], []): a cold prong carries "
            "no weights on an ordinary cond_br"
        )
    if hinted_cold_if_edges != ([], []):
        faults.append(
            f"hinted_cold_if: edges {hinted_cold_if_edges}, want ([], []): a cold prong is a block "
            "marker, not a weight"
        )
    if ordinary_cold_if_cold != 1:
        faults.append(f"ordinary_cold_if: {ordinary_cold_if_cold} cold markers, want 1: the frontend dropped the hint")
    if hinted_cold_if_cold != 1:
        faults.append(
            f"hinted_cold_if: {hinted_cold_if_cold} cold markers, want 1: the flattened cond_br "
            "dropped the label-level marker"
        )
    if ordinary_wide_cold != 1:
        faults.append(f"ordinary_wide_switch: {ordinary_wide_cold} cold markers, want 1: the frontend dropped the hint")
    if hinted_wide_cold != 1:
        faults.append(
            f"hinted_wide_switch: {hinted_wide_cold} cold markers, want 1: the master switch lost the "
            "else prong's cold assume"
        )

    # Both prongs asking for cold: one edge carries one hint, so the collapse rule decides and the
    # then prong wins. Both forms keep the marker on that prong.
    if ordinary_both_cold_edges != ([], []):
        faults.append(f"ordinary_both_cold_if: edges {ordinary_both_cold_edges}, want ([], [])")
    if hinted_both_cold_edges != ([], []):
        faults.append(
            f"hinted_both_cold_if: edges {hinted_both_cold_edges}, want ([], []): both-cold collapse "
            "leaves a marker, not a weight"
        )
    if ordinary_both_cold_cold != 1:
        faults.append(f"ordinary_both_cold_if: {ordinary_both_cold_cold} cold markers, want 1 (the then prong)")
    if hinted_both_cold_cold != 1:
        faults.append(f"hinted_both_cold_if: {hinted_both_cold_cold} cold markers, want 1 on the then prong's label")

    # A `try` is the same comparison seen from the other side. The ordinary counterpart's `lowerTry` tests
    # `is_err`, so its then prong (the error path) weighs 1; the lowered try tests `is_non_err` and
    # puts the continuation on the then prong, so the same error edge now weighs 1 on the else side.
    # A `try_cold` marks the error body's label: the error side is the else prong, and its block
    # carries the marker instead of a weight.
    if ordinary_try_edges != ([[1, 2000]], []):
        faults.append(f"ordinary_try: edges {ordinary_try_edges}, want ([[1, 2000]], []): error side weighs 1")
    if hinted_try_edges != ([[2000, 1]], []):
        faults.append(
            f"hinted_try: edges {hinted_try_edges}, want ([[2000, 1]], []): the lowered try's error arm "
            "must keep the ordinary counterpart's weight on the error side"
        )
    if ordinary_try_cold_edges != ([], []):
        faults.append(f"ordinary_try_cold: edges {ordinary_try_cold_edges}, want ([], []): cold is a block marker")
    if hinted_try_cold_edges != ([], []):
        faults.append(
            f"hinted_try_cold: edges {hinted_try_cold_edges}, want ([], []): a cold arm is a block "
            "marker, not a weight"
        )
    if ordinary_try_cold_cold != 1:
        faults.append(f"ordinary_try_cold: {ordinary_try_cold_cold} cold markers, want 1: the frontend dropped the hint")
    if hinted_try_cold_cold != 1:
        faults.append(f"hinted_try_cold: {hinted_try_cold_cold} cold markers, want 1 on the error body's label")
    if ordinary_try_aggregate_edges != ([[1, 2000]], []):
        faults.append(f"ordinary_try_aggregate: edges {ordinary_try_aggregate_edges}, want ([[1, 2000]], [])")
    if hinted_try_aggregate_edges != ([[2000, 1]], []):
        faults.append(
            f"hinted_try_aggregate: edges {hinted_try_aggregate_edges}, want ([[2000, 1]], []): "
            "the by-reference payload shape lost the try edge"
        )

    # The payload read must stand on the success arm: the error arm has no consumer for it, so a
    # read before the branch or inside the error body is paid on a path that never uses the value.
    for name in ("ordinary_try", "hinted_try", "ordinary_try_aggregate", "hinted_try_aggregate"):
        try_payload_placement(name, bodies[name])
    if faults:
        sys.exit("branch hints lost in lowering: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
