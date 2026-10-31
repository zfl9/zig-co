// error: function is a zfn; call it with 'zcall'
// @call(.auto, zfn, ...) calls a zfn directly. A zfn lowers to the zfn ABI with
// three trailing hidden parameters (task, frame, result; appended unnamed at the tail by
// AstGen, z_hidden_param_count = 3, typed *anyopaque/*anyopaque/?*anyopaque in ZIR and filled
// by position in Sema/the pass). The call ban is argument-count-independent and runs ahead of the argument-count
// check (zirBuiltinCall/zirCall), so the hidden parameters never surface as "expected 4
// argument(s)"; the diagnostic always names the real rule.
// Semantically a zfn must be started through @spawn (or called with zcall); this rejection
// is a compiler diagnostic/robustness test.
const std = @import("std");

zfn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

pub fn main() !void {
    const r = @call(.auto, leaf, .{3});
    std.debug.print("r={d}\n", .{r});
}
