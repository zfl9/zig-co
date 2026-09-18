// Real scenario: graceful shutdown (bulk termination of a connection pool) -- 4 connection handlers
// are all suspended in a long io;
// after a "shutdown signal" all are canceled in bulk -> resuming each one finishes it early (the
// z_call completion
// path checks root.canceled and returns without further processing). g_handled is only incremented
// on the normal path.
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g_handled: u32 = 0;

z_fn io() u32 {
    _ = @yield();
    _ = @yield();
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
    // NOTE: tasks stay individually named here for readability; an array of handles lowers too
    // (tests/task-array-dynamic-index.zig pins the dynamic-index case).
    const t0 = try @spawn(alloc, handler, .{0});
    const t1 = try @spawn(alloc, handler, .{1});
    const t2 = try @spawn(alloc, handler, .{2});
    const t3 = try @spawn(alloc, handler, .{3});
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    // run one round: all suspend in io
    @resume(t0, .{});
    if (t0.state != .yielded) return error.Handler0ShouldSuspend;
    @resume(t1, .{});
    if (t1.state != .yielded) return error.Handler1ShouldSuspend;
    @resume(t2, .{});
    if (t2.state != .yielded) return error.Handler2ShouldSuspend;
    @resume(t3, .{});
    if (t3.state != .yielded) return error.Handler3ShouldSuspend;
    // shutdown signal: cancel in bulk plus resume each to completion
    @cancel(t0, .{});
    @cancel(t1, .{});
    @cancel(t2, .{});
    @cancel(t3, .{});
    while (sig[0] != 1) {
        if (t0.state == .yielded) @resume(t0, .{});
        if (t0.state == .done or t0.state == .canceled) sig[0] = 1;
    }
    while (sig[1] != 1) {
        if (t1.state == .yielded) @resume(t1, .{});
        if (t1.state == .done or t1.state == .canceled) sig[1] = 1;
    }
    while (sig[2] != 1) {
        if (t2.state == .yielded) @resume(t2, .{});
        if (t2.state == .done or t2.state == .canceled) sig[2] = 1;
    }
    while (sig[3] != 1) {
        if (t3.state == .yielded) @resume(t3, .{});
        if (t3.state == .done or t3.state == .canceled) sig[3] = 1;
    }
    if (g_handled != 0) return error.HandledWant0;
}