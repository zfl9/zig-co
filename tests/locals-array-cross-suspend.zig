const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Composite-type locals (array) across a suspend (second stage: lazy type-instruction resolution
// promotes the frame slot)
// [4]u32 = array_type(4, constant u32) -- len and elem are all constants, so the lazy resolution
// succeeds -> frame slot
z_fn worker() u32 {
    var arr: [4]u32 = .{ 0, 0, 0, 0 };
    arr[0] = 1;
    _ = @yield();
    arr[1] = 2;
    _ = @yield();
    return arr[0] + arr[1];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Re-driving a done task is UB, so drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 3) return error.Want3;
}