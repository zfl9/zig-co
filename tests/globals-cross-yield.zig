const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A global variable inside a zfn across a suspend (common in event loops: global state and log counters)
var g_count: u32 = 0;
var g_buf: [4]u32 = .{ 1, 2, 3, 4 };
zfn worker() u32 {
    g_count += 1;
    g_buf[0] += 10;
    _ = @yield();
    g_count += 1;
    g_buf[2] += 20;
    _ = @yield();
    return g_count;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // 2 yields, 2 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("t:{d} g={d} buf={d}{d}{d}{d}\n", .{ n, g_count, g_buf[0], g_buf[1], g_buf[2], g_buf[3] });
    if (g_count != 2) return error.GlobalCountMismatch;
    if (g_buf[0] != 11 or g_buf[2] != 23) return error.GlobalBufMismatch;
}
