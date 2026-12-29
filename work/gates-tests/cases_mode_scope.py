"""Gate tests for the mode-scope directive the plan generator reads."""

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


@case(name="case_batch_reserved_imports")
def case_batch_reserved_imports(ctx: Fixtures):
    # A case whose module-root view comes from `@embedFile("this")`, or through a local helper
    # that uses `@import("this")`, would silently see the generated batch root instead of its own
    # source if the classifier batched it. Both must be legacy so the engine compiles them alone.
    ctx.write(
        "corpus/tooth_embed.zig",
        "const std = @import(\"std\");\n"
        "pub fn main() !void {\n"
        "    if (@embedFile(\"this\").len == 0) return error.Empty;\n"
        "}\n",
    )
    ctx.write(
        "corpus/tooth_helper.zig",
        "const std = @import(\"std\");\n"
        "const helper = @import(\"lib/helper.zig\");\n"
        "pub const marker = \"helper\";\n"
        "pub fn main() !void {\n"
        "    if (!std.mem.eql(u8, helper.marker(), marker)) return error.Mismatch;\n"
        "}\n",
    )
    ctx.write(
        "corpus/lib/helper.zig",
        "pub fn marker() []const u8 {\n"
        "    return @import(\"this\").marker;\n"
        "}\n",
    )
    return ExpectOutput(
        r"2 units \(0 batch, 2 legacy\)",
        ctx.gate("gen-case-batches.py", "--root-dir", str(ctx.path("corpus")), "--check"),
    )
