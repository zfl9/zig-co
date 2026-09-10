// Real scenario: graceful shutdown (bulk termination of a connection pool) -- 4 connection handlers
// are all suspended in a long io;
// after a "shutdown signal" all are canceled in bulk -> resuming each one finishes it early (the
// z_call completion
// path checks root.canceled and returns without further processing). g_handled is only incremented
// on the normal path.
const std = @import("std");

var g_handled: u32 = 0;

z_fn io() u32 {
    @yield();
    @yield();
    return 1;
}

z_fn handler(id: u32) u32 {
    const r = z_call io();
    g_handled += 1; // normal completion path
    return r + id;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, handler, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, handler, .{0});
    tasks[1] = try @spawn(alloc, handler, .{1});
    tasks[2] = try @spawn(alloc, handler, .{2});
    tasks[3] = try @spawn(alloc, handler, .{3});
    // run one round: all suspend in io
    for (&sig, 0..) |*s, i| {
        s.* = @resume(tasks[i]);
        if (s.* != 0) std.debug.panic("handler{d} should suspend, got {d}", .{ i, s.* });
    }
    // shutdown signal: cancel in bulk plus resume each to completion
    for (0..4) |i| @cancel(tasks[i]);
    for (&sig, 0..) |*s, i| {
        while (s.* != 1) {
            s.* = @resume(tasks[i]);
        }
    }
    if (g_handled != 0) std.debug.panic("graceful: handled want 0, got {d}", .{g_handled});
}