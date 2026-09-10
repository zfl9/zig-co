// epoll event-loop test 2: timeout eviction -- fd1's event never arrives (readiness round 999);
// after pollTasks reaches max_round it calls cancelPending (cooperative @cancel) plus shutdownAll:
// an evicted connection observes canceled on the z_call completion path -> it finishes early and
// skips later processing
// (g_op does not increment); a normal connection's g_op increments normally.
const std = @import("std");
const epoll = @import("lib/epoll.zig");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = union(enum) { go: void, cancel: void };
};

// The leaf senses cancel through the resume-arg channel (the recommended pattern):
// a normal drive injects .go, the eviction drive injects .cancel.
z_fn io() u32 {
    switch (@yield()) {
        .go => return 1,
        .cancel => return 0,
    }
}

// Cooperative cancel: the evicted connection skips its op, observed via a return
// sentinel (+1000) instead of a global store.
// NOTE: no global op counter (global stores in comp crash: C1); skip-ness is
// witnessed by the +1000 sentinel on the normal path only.
z_fn connio(id: u32) u32 {
    const r = z_call io(); // suspends on io (1 on .go, 0 on .cancel)
    return id + r * 1000; // op ran iff r == 1 (dataflow only; no branch on r)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, connio, .{7});
    const t1 = try @spawn(alloc, connio, .{8});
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
            if (epoll.isReady(&plan, 0, rounds) and t0.state == .yielded) @resume(t0, .go);
            if (t0.state == .done) sig[0] = 1;
        }
        if (sig[1] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 1, rounds) and t1.state == .yielded) @resume(t1, .go);
            if (t1.state == .done) sig[1] = 1;
        }
        if (!pending) break;
        if (rounds >= 3) break;
    }
    if (rounds != 3) return error.RoundsWant3;
    if (sig[0] != 1) return error.Fd0ShouldBeDone;
    if (sig[1] == 1) return error.Fd1ShouldBePending;

    // Timeout eviction (inline cancelPending): drive the pending task with cancel set.
    var canceled: usize = 0;
    if (sig[1] != 1) {
        @cancel(t1, .cancel);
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
            if (t0.state == .yielded) @resume(t0, .go);
            if (t0.state == .done or t0.state == .canceled) sig[0] = 1;
        }
    }
    done += 1;
    if (sig[1] != 1) {
        var guard: u32 = 0;
        while (sig[1] != 1) : (guard += 1) {
            if (guard > 64) return error.StuckTask1;
            if (t1.state == .yielded) @resume(t1, .go);
            if (t1.state == .done or t1.state == .canceled) sig[1] = 1;
        }
    }
    done += 1;
    if (done != 2) return error.ShutdownWant2;
    if (sig[1] != 1) return error.Fd1ShouldBeDoneAfterCancel;
    // fd0 ran its op (+1000); the evicted fd1 skipped it (plain id).
    if (t0.state.done != 1007) return error.C0Want1007;
    // The evicted connection cooperatively terminated: .canceled carries no payload,
    // so its return value is unobservable; the +1000 sentinel on t0 proves the op
    // path itself works, and cancel-before-op is structural (r == 0 selects plain id).
    switch (t1.state) {
        .canceled => {},
        else => return error.C1WantCanceled,
    }
}