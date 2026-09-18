const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
const Point = struct { x: i32, y: i32 };
// Multiple parameters and types: u32 + struct + bool used across a suspend (the frame params slot layout;
// a non-scalar type parameter entering the frame is copied and aligned)
z_fn worker(n: u32, p: Point, b: bool) u32 {
    _ = @yield();
    const r: u32 = @intCast(p.x + p.y);
    return r + n + @intFromBool(b); // 30 + 2 + 1 = 33
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{2, Point{ .x = 10, .y = 20 }, true});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 33) return error.ValueMismatch;
}
