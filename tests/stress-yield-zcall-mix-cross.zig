const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: @yield x5 alternating with z_call x5 (a deep frame chain plus multiple children slots).
// s is passed as the argument to leaf(s)=s+1 -> exponential growth 0->1->3->7->15->31.
// (2026-09-03 correction: an earlier assertion had want 5 by mistake -- assuming leaf always adds 1;
// in fact s is passed to leaf as an argument and leaf(s)=s+1, so s doubles and adds one each time.
// The behavior was always correct.)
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
z_fn worker() u32 {
    var s: u32 = 0;
    s += z_call leaf(s);
    _ = z_call yield_leaf();
    s += z_call leaf(s);
    _ = z_call yield_leaf();
    s += z_call leaf(s);
    _ = z_call yield_leaf();
    s += z_call leaf(s);
    _ = z_call yield_leaf();
    s += z_call leaf(s);
    _ = z_call yield_leaf();
    return s;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 31) return error.StressMixFail;
    std.debug.print("ok stress-yield-zcall-mix: 31\n", .{});
}
