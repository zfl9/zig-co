"""Teeth for the mode-scope directive the plan generator reads."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectOutput, ExpectRed, case

BASE = """const std = @import("std");

pub fn main() !void {
    var value: u32 = 1;
    value += 1;
    if (value != 2) @panic("mode scope tooth");
}
"""


def _corpus(ctx: Fixtures, text: str):
    ctx.write("corpus/tooth.zig", text)
    return ctx.gate("gen-case-batches.py", "--root-dir", str(ctx.path("corpus")), "--check")


@case(name="mode_scope_marker")
def mode_scope_marker(ctx: Fixtures):
    marked = BASE.replace("const std", "// mode-scope: safety-only\nconst std", 1)
    return ExpectOutput("mode-scope: 1 safety-only case", _corpus(ctx, marked))


@case(name="mode_scope_typo")
def mode_scope_typo(ctx: Fixtures):
    marked = BASE.replace("const std", "// mode-scope: safety-onyl\nconst std", 1)
    return ExpectRed("unknown mode scope", _corpus(ctx, marked))


@case(name="mode_scope_duplicate")
def mode_scope_duplicate(ctx: Fixtures):
    marked = BASE.replace(
        "const std",
        "// mode-scope: safety-only\n// mode-scope: safety-only\nconst std",
        1,
    )
    return ExpectRed("duplicate mode scope", _corpus(ctx, marked))


@case(name="mode_scope_near_miss")
def mode_scope_near_miss(ctx: Fixtures):
    # A comment that names the term without spelling the directive must not read as "no scope":
    # the case would then run in a release matrix and report the feature it exists to prove.
    marked = BASE.replace("const std", "// see mode-scope: for the directive\nconst std", 1)
    return ExpectRed("malformed mode scope directive", _corpus(ctx, marked))
