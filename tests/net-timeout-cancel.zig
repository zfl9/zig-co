// Real scenario: a timeout cancel storm -- 4 "connections" have different io durations (different
// callee yield counts);
// after round 2 the scheduler cancels all unfinished ones in bulk (timeout decision), and the next
// round finishes them all early.
// The done counter is incremented only by naturally completed connections -- a canceled one returns
// early and does not increment.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

var g_done: u32 = 0;

zfn io(len: u32) u32 {
    var i: u32 = 0;
    while (i < len) : (i += 1) {
        _ = @yield();
    }
    return len;
}

zfn conn(id: u32) u32 {
    // the larger the id the longer the io (0/2/6/10 rounds)
    const len: u32 = if (id == 0) 0 else id * 2; // bound for readability; expressions work too
    const r = zcall io(len);
    if (id == 0) g_done += 1; // only the shortest one can finish naturally
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // NOTE: tasks stay individually named here for readability; an array of handles lowers too
    // (tests/task-array-dynamic-index.zig pins the dynamic-index case).
    const t0 = try @spawn(alloc, conn, .{0});
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, conn, .{1});
    defer t1.free(alloc);
    const t2 = try @spawn(alloc, conn, .{2});
    defer t2.free(alloc);
    const t3 = try @spawn(alloc, conn, .{3});
    defer t3.free(alloc);
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    var round: u32 = 0;
    while (true) {
        round += 1;
        if (round > 10) return error.TooManyRounds;
        var all_done = true;
        if (sig[0] != 1) {
            if (t0.state == .yielded) @resume(t0, .{});
            if (t0.state == .done or t0.state == .canceled) sig[0] = 1 else all_done = false;
        }
        if (sig[1] != 1) {
            if (t1.state == .yielded) @resume(t1, .{});
            if (t1.state == .done or t1.state == .canceled) sig[1] = 1 else all_done = false;
        }
        if (sig[2] != 1) {
            if (t2.state == .yielded) @resume(t2, .{});
            if (t2.state == .done or t2.state == .canceled) sig[2] = 1 else all_done = false;
        }
        if (sig[3] != 1) {
            if (t3.state == .yielded) @resume(t3, .{});
            if (t3.state == .done or t3.state == .canceled) sig[3] = 1 else all_done = false;
        }
        if (all_done) break;
        if (round == 2) { // timeout decision: cancel everything still suspended
            if (sig[0] != 1) @cancel(t0, .{});
            if (sig[1] != 1) @cancel(t1, .{});
            if (sig[2] != 1) @cancel(t2, .{});
            if (sig[3] != 1) @cancel(t3, .{});
        }
    }
    // Cancel semantics: @yield observes cancellation; a cancel request also drives the task
    // once (@cancel = canceling + resume), so the timeout decision at the end of round 2
    // advances the cancelled tasks one extra step. io(6) needs 7 drives (spawn = first,
    // r1..r5 = five more, cancel = seventh); its last drive falls in round 5, where the
    // the lowered zfn returns with canceling set -> state .canceled. t0 is the only natural finisher.
    if (round != 5) return error.RoundsWant5;
    if (g_done != 1) return error.DoneWant1;
}
