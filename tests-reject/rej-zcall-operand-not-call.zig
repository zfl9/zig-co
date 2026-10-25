// error: z_call operand must be a function call
// z_call wraps a call expression, so its operand must be one: a bare value (or any non-call
// expression) is rejected by the AstGen shape gate (tree.fullCall returns null) before Sema
// ever sees a callee. A `.field_access` callee is accepted now (positive coverage:
// tests/zcall-method-syntax.zig), so the shape gate only rejects operands that are not calls.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf(v: u32) u32 {
    g += v;
    _ = @yield();
    return g;
}
z_fn caller(v: u32) u32 {
    const not_a_call: u32 = v;
    return z_call not_a_call;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, .{});
}
