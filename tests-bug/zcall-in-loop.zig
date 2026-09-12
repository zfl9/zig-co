const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Boundary: z_call inside a while loop (two iterations, each suspending in the z_call)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        acc += z_call leaf(i + 1);
        _ = @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Drive exactly to completion (signals are gone; re-driving done is UB).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 3) return error.Want3;
}
