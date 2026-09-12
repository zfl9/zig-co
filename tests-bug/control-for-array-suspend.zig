const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 { _ = @yield(); return v * 2; }
z_fn worker() u32 {
    const arr = [_]u32{ 1, 2, 3, 4 };
    var acc: u32 = 0;
    for (arr) |x| {
        acc += z_call leaf(x);
        _ = @yield();
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 20) return error.Want20;
}
