// error: zcall operand must be a function call
// zcall wraps a call expression, so its operand must be one: a bare value (or any non-call
// expression) is rejected by the AstGen shape gate (tree.fullCall returns null) before Sema
// ever sees a callee. A `.field_access` callee is accepted now (positive coverage:
// tests/zcall-method-syntax.zig), so the shape gate only rejects operands that are not calls.
const std = @import("std");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
var g: u32 = 0;

zfn leaf(v: u32) u32 {
    g += v;
    @yield();
    return g;
}
zfn caller(v: u32) u32 {
    const not_a_call: u32 = v;
    return zcall not_a_call;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, {});
}
