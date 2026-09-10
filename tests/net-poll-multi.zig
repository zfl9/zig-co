// Real scenario: multiplexed polling -- 5 connections become ready in different rounds (event arrival skew);
// the epoll library dispatches by the readiness table; a handler uses an enum event plus switch dispatch and
// writes results back to each slot. Coverage: an array task pool, interleaved readiness rounds,
// switch dispatch.
const std = @import("std");
const epoll = @import("lib/epoll.zig");

const Ev = enum { read, compute, write };

z_fn handler(id: u32) u32 {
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
        @yield();
    }
    return acc;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, handler, .{0}));
    var tasks: [5]F = undefined;
    var sig: [5]u8 = .{ 0, 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, handler, .{1});
    tasks[1] = try @spawn(alloc, handler, .{2});
    tasks[2] = try @spawn(alloc, handler, .{3});
    tasks[3] = try @spawn(alloc, handler, .{4});
    tasks[4] = try @spawn(alloc, handler, .{5});
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
        .{ .fd = 2, .round = 2, .event = .writable },
        .{ .fd = 3, .round = 4, .event = .timer },
        .{ .fd = 4, .round = 3, .event = .readable },
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 20);
    // handler(id): acc=id; read: +10; compute: *2; write: nothing
    //   id=1: (1+10)*2=22; id=2: 24; id=3: 26; id=4: 28; id=5: 30
    if (tasks[0].result != 22) std.debug.panic("m0 want 22, got {d}", .{tasks[0].result});
    if (tasks[1].result != 24) std.debug.panic("m1 want 24, got {d}", .{tasks[1].result});
    if (tasks[2].result != 26) std.debug.panic("m2 want 26, got {d}", .{tasks[2].result});
    if (tasks[3].result != 28) std.debug.panic("m3 want 28, got {d}", .{tasks[3].result});
    if (tasks[4].result != 30) std.debug.panic("m4 want 30, got {d}", .{tasks[4].result});
    for (sig) |s| if (s != 1) std.debug.panic("not all done", .{});
    // fd3 ready at r4 -> 3 suspends, completing in round 7 (the completion round included)
    if (rounds != 7) std.debug.panic("rounds want 7, got {d}", .{rounds});
}
