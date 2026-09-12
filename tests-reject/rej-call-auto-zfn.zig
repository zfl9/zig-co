// error: expected 4 argument(s), found 1
// @call(.auto, z_fn, ...) calls a z_fn directly -- z_fn lowers to an actor signature with
// three trailing hidden parameters (task, frame, result; appended unnamed at the tail by
// AstGen, z_hidden_param_count = 3, typed *anyopaque/*anyopaque/?*anyopaque in ZIR and filled
// by position in Sema/the pass). @call's stock arity check is not z-aware (only z_call
// subtracts the hidden count), so every parameter is counted: the call site must pass
// 4 arguments (1 user + 3 hidden), hence one argument cannot match.
// Semantically a z_fn must be started through @spawn (or called with z_call); this rejection
// is a compiler diagnostic/robustness test.
const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    const r = @call(.auto, leaf, .{3});
    std.debug.print("r={d}\n", .{r});
}
