"""Teeth that doctor a transcript or an instrumented run directory."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectRed, Skip, case


@case
def annot(ctx: Fixtures):
    log = ctx.live_reject_log("tests-reject")
    path = ctx.copy(log)
    ctx.remove_lines(path, lambda line: "error:" in line)
    return ExpectRed("FAIL", ctx.gate("check-reject-annotations.py", ctx.dir()))


@case
def dup(ctx: Fixtures):
    log = ctx.live_reject_log("tests-reject")
    path = ctx.copy(log)
    lines = path.read_text(errors="replace").splitlines(True)
    first = next(line for line in lines if "error:" in line)
    path.write_text("".join(lines + [first]))
    return ExpectRed("duplicate diagnostics check: FAIL",
                     ctx.gate("check-duplicate-diagnostics.py", ctx.dir()))


def _iterator_log(ctx: Fixtures):
    main = ctx.repo / "work/log/run-reject"
    if not main.is_dir():
        raise Skip("need both reject transcripts with a live iterator case")
    return main, ctx.live_reject_log("tests-probe/iterator-reject")


@case
def annot_side(ctx: Fixtures):
    main, log = _iterator_log(ctx)
    path = ctx.copy(log)
    ctx.remove_lines(path, lambda line: "error:" in line)
    return ExpectRed("FAIL", ctx.gate("check-reject-annotations.py", main, ctx.dir()))


@case
def dup_side(ctx: Fixtures):
    main, log = _iterator_log(ctx)
    path = ctx.copy(log)
    lines = path.read_text(errors="replace").splitlines(True)
    first = next(line for line in lines if "error:" in line)
    path.write_text("".join(lines + [first]))
    return ExpectRed("duplicate diagnostics check: FAIL",
                     ctx.gate("check-duplicate-diagnostics.py", main, ctx.dir()))
