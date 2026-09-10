// epoll event-loop test 2: timeout eviction -- fd1's event never arrives (readiness round 999);
// after pollTasks reaches max_round it calls cancelPending (cooperative @cancel) plus shutdownAll:
// an evicted connection observes canceled on the z_call completion path -> it finishes early and
// skips later processing
// (g_op does not increment); a normal connection's g_op increments normally.
const std = @import("std");
const epoll = @import("lib/epoll.zig");

var g_op: u32 = 0; // count normal completion paths (a canceled one does not increment)

z_fn io() u32 {
    @yield();
    return 1;
}

z_fn connio(id: u32) u32 {
    _ = z_call io(); // suspends on io; returns early on this path after cancel
    g_op += 1;
    return id;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, connio, .{0}));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, connio, .{7});
    tasks[1] = try @spawn(alloc, connio, .{8});
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 999, .event = .readable }, // the event never arrives
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 3);
    if (rounds != 3) std.debug.panic("epoll-timeout: rounds want 3, got {d}", .{rounds});
    if (sig[0] != 1) std.debug.panic("epoll-timeout: fd0 should be done", .{});
    if (sig[1] == 1) std.debug.panic("epoll-timeout: fd1 should be pending", .{});
    if (g_op != 1) std.debug.panic("epoll-timeout: g_op want 1, got {d}", .{g_op});
    // timeout eviction plus graceful shutdown
    const canceled = epoll.cancelPending(F, &tasks, &sig);
    if (canceled != 1) std.debug.panic("epoll-timeout: cancel want 1, got {d}", .{canceled});
    const done = epoll.shutdownAll(F, &tasks, &sig);
    if (done != 2) std.debug.panic("epoll-timeout: shutdown want 2, got {d}", .{done});
    if (sig[1] != 1) std.debug.panic("epoll-timeout: fd1 should be done after cancel", .{});
    if (g_op != 1) std.debug.panic("epoll-timeout: canceled conn must not run op (got {d})", .{g_op});
    if (tasks[0].result != 7) std.debug.panic("epoll-timeout: c0 want 7, got {d}", .{tasks[0].result});
}