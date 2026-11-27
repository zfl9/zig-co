// epoll event-loop test 1: basic scheduling -- 4 connections become ready in different rounds
// (simulating event arrival skew);
// pollTasks drives by the readiness table and asserts each connection's completion round and result
// (read -> process (zcall) -> write).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const epoll = @import("lib/epoll.zig");

pub const ZTaskContext = struct {
    pub const Result = i32;
    pub const ResumeArg = struct {};
};

zfn proc(id: u32) i32 {
    _ = @yield();
    return @as(i32, @intCast(id * 100));
}

// connection handler: stage 1 read (yield) -> stage 2 process (zcall) -> stage 3 write (yield)
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn connio(id: u32) i32 {
    _ = zcall yield_leaf();
    const v = zcall proc(id);
    _ = zcall yield_leaf();
    return v + 1;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // NOTE: tasks stay individually named here for readability; an array of handles lowers too
    // (tests/task-array-dynamic-index.zig pins the dynamic-index case).
    const t0 = try @spawn(alloc, connio, .{1});
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, connio, .{2});
    defer t1.free(alloc);
    const t2 = try @spawn(alloc, connio, .{3});
    defer t2.free(alloc);
    const t3 = try @spawn(alloc, connio, .{4});
    defer t3.free(alloc);
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
        .{ .fd = 2, .round = 3, .event = .readable },
        .{ .fd = 3, .round = 4, .event = .readable },
    };
    // Inline dispatch, unrolled per task (see NOTE above). A connection ready in round r
    // needs 3 resumes to finish (3 stages) -> it completes in round r+2;
    // fd3 ready at r4 -> the 3rd resume in round 6, completing in round 7
    // (the completion round included).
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
        if (!pending) break;
        if (rounds >= 10) break;
    }
    if (rounds != 7) return error.RoundsWant7;
    if (sig[0] != 1 or sig[1] != 1 or sig[2] != 1 or sig[3] != 1) {
        return error.NotAllDone;
    }
    // conn id=1: proc(1)=100 -> +1 = 101 ...
    if (t0.state.done != 101) return error.C0Want101;
    if (t1.state.done != 201) return error.C1Want201;
    if (t2.state.done != 301) return error.C2Want301;
    if (t3.state.done != 401) return error.C3Want401;
}
