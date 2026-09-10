// error: expected 2 argument(s), found 1
// @call(.auto, z_fn, ...) calls a z_fn directly -- z_fn lowers to a two-hidden-parameter actor
// signature (*@Task, *Frame), so @call checks the ordinary arity: one argument cannot match two parameters.
// Semantically a z_fn must be started through @spawn; this rejection is a compiler
// diagnostic/robustness test.
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    const r = @call(.auto, leaf, .{3});
    std.debug.print("r={d}\n", .{r});
}
