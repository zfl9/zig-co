const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
const P = struct { x: u32, y: u32 };
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var grid = [_]P{ .{ .x = 1, .y = 2 }, .{ .x = 3, .y = 4 } };
    grid[0].x += z_call leaf(10);
    _ = z_call yield_leaf();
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
