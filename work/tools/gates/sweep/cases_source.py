"""Teeth for gates that take a path into the lowered pass."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectGreen, ExpectRed, case


@case
def borrow(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.append(root / "z_lowering.zig", "\nconst stolen_handle = body_handle.get();\n")
    return ExpectRed("bound_get CHECK",
                     ctx.gate("check-borrow-lifetimes.py", root / "z_lowering.zig"))


@case
def unwrap_in_test(ctx: Fixtures):
    root = ctx.clone_pass()
    ctx.append(root / "z_lowering.zig", """
test "an unwrap inside a test declaration stays green" {
    const optional: ?u32 = 7;
    try std.testing.expectEqual(@as(u32, 7), optional.?);
}
""")
    return ExpectGreen(ctx.gate("check-optional-unwraps.py",
                                "--facade", root / "z_lowering.zig"))
