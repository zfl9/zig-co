// epoll event-loop test 1: basic scheduling -- 4 connections become ready in different rounds
// (simulating event arrival skew);
// pollTasks drives by the readiness table and asserts each connection's completion round and result
// (read -> process (z_call) -> write).
const std = @import("std");
const epoll = @import("lib/epoll.zig");

z_fn proc(id: u32) i32 {
    @yield();
    return @as(i32, @intCast(id * 100));
}

// connection handler: stage 1 read (yield) -> stage 2 process (z_call) -> stage 3 write (yield)
z_fn connio(id: u32) i32 {
    @yield();
    const v = z_call proc(id);
    @yield();
    return v + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, connio, .{0}));
    var tasks: [4]F = undefined;
    var sig: [4]u8 = .{ 0, 0, 0, 0 };
    tasks[0] = try @spawn(alloc, connio, .{1});
    tasks[1] = try @spawn(alloc, connio, .{2});
    tasks[2] = try @spawn(alloc, connio, .{3});
    tasks[3] = try @spawn(alloc, connio, .{4});
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
        .{ .fd = 2, .round = 3, .event = .readable },
        .{ .fd = 3, .round = 4, .event = .readable },
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // a connection ready in round r needs 3 resumes to finish (3 stages) -> it completes in round r+2;
    // fd3 ready at r4 -> the 3rd resume in round 6, completing in round 7 (the completion round included)
    if (rounds != 7) std.debug.panic("epoll-basic: rounds want 7, got {d}", .{rounds});
    if (sig[0] != 1 or sig[1] != 1 or sig[2] != 1 or sig[3] != 1) {
        std.debug.panic("epoll-basic: not all done {d}{d}{d}{d}", .{ sig[0], sig[1], sig[2], sig[3] });
    }
    // conn id=1: proc(1)=100 -> +1 = 101 ...
    if (tasks[0].result != 101) std.debug.panic("epoll-basic: c0 want 101, got {d}", .{tasks[0].result});
    if (tasks[1].result != 201) std.debug.panic("epoll-basic: c1 want 201, got {d}", .{tasks[1].result});
    if (tasks[2].result != 301) std.debug.panic("epoll-basic: c2 want 301, got {d}", .{tasks[2].result});
    if (tasks[3].result != 401) std.debug.panic("epoll-basic: c3 want 401, got {d}", .{tasks[3].result});
}