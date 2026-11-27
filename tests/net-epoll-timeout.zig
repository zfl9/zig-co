// epoll event-loop test 2: timeout eviction -- fd1's event never arrives (readiness round 999);
// after pollTasks reaches max_round it calls cancelPending (cooperative @cancel) plus shutdownAll:
// an evicted connection observes canceled on the zcall completion path -> it finishes early and
// skips later processing
// (g_op does not increment); a normal connection's g_op increments normally.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const epoll = @import("lib/epoll.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_op: u32 = 0; // count normal completion paths (a canceled one does not increment)

zfn io() u32 {
    _ = @yield();
    return 1;
}

zfn connio(id: u32) u32 {
    _ = zcall io(); // suspends on io; returns early on this path after cancel
    g_op += 1;
    return id;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, connio, .{7});
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, connio, .{8});
    defer t1.free(alloc);
    var sig: [2]u8 = .{ 0, 0 };
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 999, .event = .readable }, // the event never arrives
    };
    // Inline dispatch, unrolled per task (max 3 rounds; fd1's event never arrives).
    var rounds: u32 = 0;
    while (true) {
        rounds += 1;
        var pending = false;
        if (sig[0] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 0, rounds) and t0.state == .yielded) @resume(t0, .{});
            if (t0.state == .done) sig[0] = 1;
        }
        if (sig[1] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 1, rounds) and t1.state == .yielded) @resume(t1, .{});
            if (t1.state == .done) sig[1] = 1;
        }
        if (!pending) break;
        if (rounds >= 3) break;
    }
    if (rounds != 3) return error.RoundsWant3;
    if (sig[0] != 1) return error.Fd0ShouldBeDone;
    if (sig[1] == 1) return error.Fd1ShouldBePending;
    if (g_op != 1) return error.GopWant1;

    // Timeout eviction (inline cancelPending): drive the pending task with cancel set.
    var canceled: usize = 0;
    if (sig[1] != 1) {
        @cancel(t1, .{});
        if (t1.state == .done or t1.state == .canceled) sig[1] = 1;
        canceled += 1;
    }
    if (canceled != 1) return error.CancelWant1;
    // Graceful shutdown (inline shutdownAll): all tasks complete.
    var done: usize = 0;
    if (sig[0] != 1) {
        var guard: u32 = 0;
        while (sig[0] != 1) : (guard += 1) {
            if (guard > 64) return error.StuckTask0;
            if (t0.state == .yielded) @resume(t0, .{});
            if (t0.state == .done or t0.state == .canceled) sig[0] = 1;
        }
    }
    done += 1;
    if (sig[1] != 1) {
        var guard: u32 = 0;
        while (sig[1] != 1) : (guard += 1) {
            if (guard > 64) return error.StuckTask1;
            if (t1.state == .yielded) @resume(t1, .{});
            if (t1.state == .done or t1.state == .canceled) sig[1] = 1;
        }
    }
    done += 1;
    if (done != 2) return error.ShutdownWant2;
    if (sig[1] != 1) return error.Fd1ShouldBeDoneAfterCancel;
    if (g_op != 1) return error.CanceledConnMustNotRunOp;
    if (t0.state.done != 7) return error.C0Want7;
}
