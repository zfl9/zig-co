const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 { _ = @yield(); return v; }
const P = struct { x: u32, y: u32 };
z_fn worker() u32 {
    var grid = [_]P{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 4 } };
    grid[0].x += z_call leaf(10);
    _ = @yield();
    grid[1].y += z_call leaf(20);
    return grid[0].x * 100 + grid[1].y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 1124) return error.Want1124;
}
