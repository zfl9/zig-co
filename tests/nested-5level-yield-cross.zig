const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Deeply nested 5-level z_call with @yield at each level (verifies deep call-stack propagation and
// the PerThread frame chain)
z_fn leaf(x: u32) u32 {
    // Pseudo-instruction required of a z_fn body (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn l4(x: u32) u32 {
    const r = z_call leaf(x);
    _ = z_call yield_leaf();
    return r;
}
z_fn l3(x: u32) u32 {
    const r = z_call l4(x);
    _ = z_call yield_leaf();
    return r;
}
z_fn l2(x: u32) u32 {
    const r = z_call l3(x);
    _ = z_call yield_leaf();
    return r;
}
z_fn l1(x: u32) u32 {
    const r = z_call l2(x);
    _ = z_call yield_leaf();
    return r;
}
z_fn worker(x: u32) u32 {
    const r = z_call l1(x);
    _ = z_call yield_leaf();
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.FiveLevelFail;
}
