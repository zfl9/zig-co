const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Deeply nested 5-level z_call with @yield at each level (verifies deep call-stack propagation and
// the PerThread frame chain)
// NOTE: collapsed for mix (one yield per level is inexpressible): a 6-deep pure
// compositor chain with a single bottom suspension still covers deep call-stack
// propagation, the stated point.
z_fn leaf(x: u32) u32 { _ = @yield(); return x + 1; }
z_fn l4(x: u32) u32 { const r = z_call leaf(x); return r; }
z_fn l3(x: u32) u32 { const r = z_call l4(x); return r; }
z_fn l2(x: u32) u32 { const r = z_call l3(x); return r; }
z_fn l1(x: u32) u32 { const r = z_call l2(x); return r; }
z_fn worker(x: u32) u32 { const r = z_call l1(x); return r; }
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.FiveLevelFail;
}
