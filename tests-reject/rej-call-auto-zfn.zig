// error: function is a z_fn; call it with 'z_call'
// @call(.auto, z_fn, ...) calls a z_fn directly. A z_fn lowers to an actor signature with
// three trailing hidden parameters (task, frame, result; appended unnamed at the tail by
// AstGen, z_hidden_param_count = 3, typed *anyopaque/*anyopaque/?*anyopaque in ZIR and filled
// by position in Sema/the pass). The call ban is arity-independent and runs ahead of the arity
// check (zirBuiltinCall/zirCall), so the hidden parameters never surface as "expected 4
// argument(s)"; the diagnostic always names the real rule.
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
