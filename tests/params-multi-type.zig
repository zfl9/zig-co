const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const Point = struct { x: i32, y: i32 };
// Multiple parameters and types: u32 + struct + bool used across a suspend (the frame params slot layout;
// a non-scalar type parameter entering the frame is copied and aligned)
zfn worker(n: u32, p: Point, b: bool) u32 {
    _ = @yield();
    const r: u32 = @intCast(p.x + p.y);
    return r + n + @intFromBool(b); // 30 + 2 + 1 = 33
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{ 2, Point{ .x = 10, .y = 20 }, true });
    defer task.free(alloc);
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 33) return error.ValueMismatch;
}
