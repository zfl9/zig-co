// Real scenario: multiplexed polling -- 5 connections become ready in different rounds (event arrival skew);
// the epoll library dispatches by the readiness table; a handler uses an enum event plus switch dispatch and
// writes results back to each slot. Coverage: an array task pool, interleaved readiness rounds,
// switch dispatch.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const epoll = @import("lib/epoll.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Ev = enum { read, compute, write };

zfn handler(id: u32) u32 {
    // Three stages: read -> compute -> write (one suspend each, 3 suspends total)
    var stage: Ev = .read;
    var acc: u32 = id;
    var i: u32 = 0;
    while (i < 3) : (i += 1) {
        switch (stage) {
            .read => acc += 10,
            .compute => acc *= 2,
            .write => {},
        }
        if (i == 0) {
            stage = .compute;
        } else if (i == 1) {
            stage = .write;
        }
        _ = @yield();
    }
    return acc;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, handler, .{1});
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, handler, .{2});
    defer t1.free(alloc);
    const t2 = try @spawn(alloc, handler, .{3});
    defer t2.free(alloc);
    const t3 = try @spawn(alloc, handler, .{4});
    defer t3.free(alloc);
    const t4 = try @spawn(alloc, handler, .{5});
    defer t4.free(alloc);
    var sig: [5]u8 = .{ 0, 0, 0, 0, 0 };
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
        .{ .fd = 2, .round = 2, .event = .writable },
        .{ .fd = 3, .round = 4, .event = .timer },
        .{ .fd = 4, .round = 3, .event = .readable },
    };
    // Inline dispatch, unrolled per task (3 suspends each; fd3 ready at r4 completes
    // in round 7, the final all-done round included).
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
        if (sig[2] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 2, rounds) and t2.state == .yielded) @resume(t2, .{});
            if (t2.state == .done) sig[2] = 1;
        }
        if (sig[3] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 3, rounds) and t3.state == .yielded) @resume(t3, .{});
            if (t3.state == .done) sig[3] = 1;
        }
        if (sig[4] != 1) {
            pending = true;
            if (epoll.isReady(&plan, 4, rounds) and t4.state == .yielded) @resume(t4, .{});
            if (t4.state == .done) sig[4] = 1;
        }
        if (!pending) break;
        if (rounds >= 20) break;
    }
    // handler(id): acc=id; read: +10; compute: *2; write: nothing
    //   id=1: (1+10)*2=22; id=2: 24; id=3: 26; id=4: 28; id=5: 30
    if (t0.state.done != 22) return error.M0Want22;
    if (t1.state.done != 24) return error.M1Want24;
    if (t2.state.done != 26) return error.M2Want26;
    if (t3.state.done != 28) return error.M3Want28;
    if (t4.state.done != 30) return error.M4Want30;
    for (sig) |s| if (s != 1) return error.NotAllDone;
    // fd3 ready at r4 -> 3 suspends, completing in round 7 (the completion round included)
    if (rounds != 7) return error.RoundsWant7;
}
