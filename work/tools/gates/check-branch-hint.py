#!/usr/bin/env python3
"""Check that a lowered zfn keeps the branch hints of the source it was lowered from.

`@branchHint` is not a runtime value: `Air.CondBr` and `Air.SwitchBr` carry the hint per prong, and
the pass rewrites a `cond_br` into `z_cond_br` compare links and a `switch_br` into a switch whose
case bodies jump to labels. A hint dropped during either rewrite changes nothing a test can
observe -- the same arms run, the same values come back -- so only the pre-optimization IR shows
it: with the hint dropped, the plain twin's branch carries `!prof` branch_weights and the lowered
one carries none for that edge.

The case (`tests/zfn-branch-hint.zig`) holds one plain and one lowered shape for each source form
the pass rewrites: an `if` (`Air.CondBr`), a user `switch` (`Air.SwitchBr` with items, a multi-item
case and a range case), an eleven-case `switch` whose last case and else prong land in the second
packed hint bag, and a loop switch whose head re-dispatches through `continue :sw`. Both sides are
asserted. The plain side is the positive control: it proves the frontend still attaches the hint, so
a parse that silently finds nothing cannot read as success. The lowered side is the subject. The
loop switch reuses `plain_switch`'s case list and hints; its own plain twin (`plain_loop_switch`)
is the runtime value control, because the backend's loop-switch lowering uses a jump table and does
not carry the case weights.

A `cold` prong is not a weight: it is an `llvm.assume` carrying the `"cold"` operand bundle, so the
gate counts that call too. The plain `if` has one (the then prong's block); the lowered `if` has
none -- a flattened `cond_br` has no block of its own for the assume, and the label it branches to
carries no single-entry proof, so dropping the marker is the documented boundary. Pinning the absence
makes a later implementation of per-edge cold fail here instead of changing behavior unnoticed. A
master switch keeps its cold prong: the backend builds one block per case, so the assume is
truthful there, and the wide switch asserts that both sides carry it.

That asymmetry is the rule the docstring has to state, not just the observation: a `cold` bundle is
block-scoped, so it can only be carried by a prong whose destination block the rewrite creates
solely for it. The master `switch_br` creates one block per case and may carry the marker; a
flattened `z_cond_br` targets a `z_label` whose entry block every other jump naming that label also
shares, and the backend has no proof that a given label has a single predecessor, so attaching the
bundle could mark unrelated paths cold. `tests/zfn-branch-hint.zig` pins both sides -- the
wide switch asserts the bundle is present, `hinted_cold_if` asserts it is absent -- because a
future implementation that simply copies every `cold` marker down would otherwise look like an
improvement.

Blind spots, by construction:
  * it reads one case, so a lowering path only another program reaches is not covered;
  * the loop switch's own plain twin is not the IR reference: the backend's loop-switch path uses a
    jump table and does not carry the case weights, so the gate compares the lowered loop switch to
    `plain_switch`, whose case list and hints it reuses;
  * it asserts the presence or absence of the cold bundle, not how the optimizer later places the
    block;
  * a wide switch's second hint bag is covered for items and the else prong, not for ranges (a
    range case's hint travels on the backend's own range-test branch).

Usage:
    python3 work/tools/gates/check-branch-hint.py
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

sys.dont_write_bytecode = True

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))

from pins import run_pins  # noqa: E402 (sibling helper, located by its own marker)
from repo import LOG_ROOT  # noqa: E402 (sibling helper, located by its own marker)

CASE = "zfn-branch-hint"
RUN_ROOT = "work/log/gate-branch-hints"
# The IR belongs to the evidence of a run, so it lives in this gate's private root under work/log,
# at a fixed name: the engine takes the path as a compiler flag before the run directory exists.
IR_PATH = LOG_ROOT / "gate-branch-hints" / "ir.ll"

FUNCTION = re.compile(r"^define [^\n]*@zfn-branch-hint\.([A-Za-z_0-9]+)\(", re.M)
WEIGHTS = re.compile(r'^!(\d+) = !\{!"branch_weights"([^}]*)\}$', re.M)
COND_PROF = re.compile(r"^\s*br i1 .*? !prof !(\d+)", re.M)
# A multi-line `switch` carries its metadata on the closing bracket line.
SWITCH_PROF = re.compile(r"^\s*\], !prof !(\d+)", re.M)
# The backend prints a cold prong as an assume with an operand bundle (the bundle text is written
# verbatim by the builder). `.cold` emits no branch weights, so this call is its only trace.
COLD_BUNDLE = '[ "cold"() ]'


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


def cold_bundles(name: str, body: str) -> int:
    """Count the cold markers in one function's body."""
    count = body.count(COLD_BUNDLE)
    print(f"{name}: cold={count}")
    return count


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
        "plain_if",
        "hinted_if",
        "plain_cold_if",
        "hinted_cold_if",
        "plain_switch",
        "hinted_switch",
        "plain_loop_switch",
        "hinted_loop_switch",
        "plain_wide_switch",
        "hinted_wide_switch",
    )
    missing = [name for name in expected if name not in bodies]
    if missing:
        sys.exit(f"missing functions {missing} in {IR_PATH}: the case shape changed (found {sorted(bodies)})")
    metadata = branch_weights(ir)

    plain_if_edges = edges("plain_if", bodies["plain_if"], metadata)
    hinted_if_edges = edges("hinted_if", bodies["hinted_if"], metadata)
    plain_switch_edges = edges("plain_switch", bodies["plain_switch"], metadata)
    hinted_switch_edges = edges("hinted_switch", bodies["hinted_switch"], metadata)
    hinted_loop_edges = edges("hinted_loop_switch", bodies["hinted_loop_switch"], metadata)
    plain_wide_edges = edges("plain_wide_switch", bodies["plain_wide_switch"], metadata)
    hinted_wide_edges = edges("hinted_wide_switch", bodies["hinted_wide_switch"], metadata)
    plain_cold_if_cold = cold_bundles("plain_cold_if", bodies["plain_cold_if"])
    hinted_cold_if_cold = cold_bundles("hinted_cold_if", bodies["hinted_cold_if"])
    plain_wide_cold = cold_bundles("plain_wide_switch", bodies["plain_wide_switch"])
    hinted_wide_cold = cold_bundles("hinted_wide_switch", bodies["hinted_wide_switch"])

    faults: list[str] = []
    # Positive controls: the frontend still attaches the hints to the plain twins. Without these,
    # a source form that no longer produces a hint would make the comparison below trivially true.
    # `unlikely` on the true prong asks for weights {1, 2000}. The switch weights its `likely`
    # else prong at 2000 and its unhinted case at 1000, and both items of the hinted case at 1; the
    # range case is tested in the else block, and `unlikely` on it asks for {1, 2000} again.
    if plain_if_edges != ([[1, 2000]], []):
        faults.append(f"plain_if: edges {plain_if_edges}, want ([[1, 2000]], []): the frontend dropped the hint")
    plain_switch_conds, plain_switch_switches = plain_switch_edges
    if plain_switch_conds != [[1, 2000]]:
        faults.append(f"plain_switch: range-test weights {plain_switch_conds}, want [[1, 2000]]")
    if len(plain_switch_switches) != 1 or sorted(plain_switch_switches[0] or []) != [1, 1, 1000, 2000]:
        faults.append(f"plain_switch: switch weights {plain_switch_switches}, want one [1, 1, 1000, 2000]")

    # The subject: each lowered shape carries exactly its plain twin's edges, in the same order.
    # Weights, the case order the switch hands the backend, and the range test all count: a hint
    # dropped anywhere makes the two functions disagree.
    if hinted_if_edges != plain_if_edges:
        faults.append(f"hinted_if: edges {hinted_if_edges}, want the plain twin's {plain_if_edges}")
    if hinted_switch_edges != plain_switch_edges:
        faults.append(f"hinted_switch: edges {hinted_switch_edges}, want the plain twin's {plain_switch_edges}")
    if hinted_loop_edges != plain_switch_edges:
        faults.append(
            f"hinted_loop_switch: edges {hinted_loop_edges}, want plain_switch's {plain_switch_edges}: "
            "the loop switch head lost a case or else hint"
        )

    # The wide switch has eleven cases and an else prong, so the eleventh case and the else prong
    # live in the second hint bag: case 10 asks for `likely` (2000), the else prong for `cold`
    # (1000, the same weight as `none`, which is why the bundle count below carries the marker).
    wide_weights = [1000, 1] + [1000] * 9 + [2000]
    if plain_wide_edges[0] != []:
        faults.append(f"plain_wide_switch: cond edges {plain_wide_edges[0]}, want none")
    if plain_wide_edges[1] != [wide_weights]:
        faults.append(
            f"plain_wide_switch: switch weights {plain_wide_edges[1]}, want one {wide_weights}: "
            "the second hint bag was written or read wrong"
        )
    if hinted_wide_edges != plain_wide_edges:
        faults.append(f"hinted_wide_switch: edges {hinted_wide_edges}, want the plain twin's {plain_wide_edges}")

    # Cold is a block marker, not a weight. The plain `if` is the positive control; the lowered
    # one has none, which is the documented boundary of a flattened `cond_br` (see the module
    # docstring). The master switch keeps its else prong's marker on the backend's own case block.
    if plain_cold_if_cold != 1:
        faults.append(f"plain_cold_if: {plain_cold_if_cold} cold bundles, want 1: the frontend dropped the hint")
    if hinted_cold_if_cold != 0:
        faults.append(
            f"hinted_cold_if: {hinted_cold_if_cold} cold bundles, want 0: a flattened cond_br has no "
            "block of its own for the assume; if per-edge cold is implemented, update this gate"
        )
    if plain_wide_cold != 1:
        faults.append(f"plain_wide_switch: {plain_wide_cold} cold bundles, want 1: the frontend dropped the hint")
    if hinted_wide_cold != 1:
        faults.append(
            f"hinted_wide_switch: {hinted_wide_cold} cold bundles, want 1: the master switch lost the "
            "else prong's cold assume"
        )
    if faults:
        sys.exit("branch hints lost in lowering: " + "; ".join(faults))
    return 0


if __name__ == "__main__":
    sys.exit(main())
