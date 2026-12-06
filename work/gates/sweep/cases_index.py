"""Teeth for the index-space cast gate."""

from __future__ import annotations

from fixtures import Fixtures
from runner import ExpectGreen, ExpectRed, case


@case
def index_cast_unmarked(ctx: Fixtures):
    path = ctx.write("cast.zig", """const A = enum(u32) { a };
const B = enum(u32) { b };

fn convert(value: A) B {
    return @enumFromInt(@intFromEnum(value));
}
""")
    return ExpectRed("without a reason", ctx.gate("check-index-casts.py", path))


@case
def index_cast_marked(ctx: Fixtures):
    path = ctx.write("cast.zig", """const A = enum(u32) { a };
const B = enum(u32) { b };

fn convert(value: A) B {
    return @enumFromInt(@intFromEnum(value)); // index-cast: sweep fixture, one shared index space
}
""")
    return ExpectGreen(ctx.gate("check-index-casts.py", path))
