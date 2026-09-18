const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Boundary: z_call directly inside a return expression (no const binding, no suspend afterwards)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn worker() u32 {
    return z_call leaf(5) + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 51) return error.Want51;
}
