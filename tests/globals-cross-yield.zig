const std = @import("std");
// A global variable inside a z_fn across a suspend (common in event loops: global state and log counters)
var g_count: u32 = 0;
var g_buf: [4]u32 = .{ 1, 2, 3, 4 };
z_fn worker() u32 {
    g_count += 1;
    g_buf[0] += 10;
    @yield();
    g_count += 1;
    g_buf[2] += 20;
    @yield();
    return g_count;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    var sig: u8 = undefined;
    while (true) {
        sig = @resume(rt);
        n += 1;
        if (sig == 1) break;
    }
    std.debug.print("t:{d} g={d} buf={d}{d}{d}{d}\n", .{ n, g_count, g_buf[0], g_buf[1], g_buf[2], g_buf[3] });
    if (g_count != 2) @panic("global count mismatch");
    if (g_buf[0] != 11 or g_buf[2] != 23) @panic("global buf mismatch");
}