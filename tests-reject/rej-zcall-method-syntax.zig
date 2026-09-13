// error: z_call with method call syntax is not supported yet
// The gate is purely syntactic (AstGen.zig:10409: the callee expression is a `.field_access`
// node), so it covers namespace-qualified functions and methods alike -- AstGen cannot tell
// them apart. `z_call ns.helper(v)` is rejected here; binding first (`const f = ns.helper;`)
// makes the callee a direct identifier again and is green (see tests/method-callarg-zcall.zig
// for a method call whose argument is a z_call, which is fine). The comment at the gate says
// the relaxation belongs to the Sema stage (Callee.field already promotes the receiver).
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
const ns = struct {
    pub const helper = zhelper;
};
z_fn zhelper(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn caller(v: u32) u32 {
    return z_call ns.helper(v);
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{@as(u32, 41)});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 42) return error.Want42;
}
