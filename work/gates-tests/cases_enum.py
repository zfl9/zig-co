"""Gate tests for the chained enum cast gate."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectGreen, ExpectRed, case


@case
def enum_cast_unmarked(ctx: Fixtures):
    path = ctx.write("cast.zig", """const A = enum(u32) { a };
const B = enum(u32) { b };

fn convert(value: A) B {
    return @enumFromInt(@intFromEnum(value));
}
""")
    return ExpectRed("without a reason", ctx.gate("check-enum-casts.py", path))


@case
def enum_cast_marked(ctx: Fixtures):
    path = ctx.write("cast.zig", """const A = enum(u32) { a };
const B = enum(u32) { b };

fn convert(value: A) B {
    return @enumFromInt(@intFromEnum(value)); // enum-cast: gate test fixture, marker exercises the accepted path
}
""")
    return ExpectGreen(ctx.gate("check-enum-casts.py", path))
