// epoll event-loop test 3: error fallback -- when a connection's processing fails (z_call returns
// error.TooBig)
// catch falls back to 0 (an explicit var binding, supported after the V59 B2 fix); a successful
// connection gets its value normally.
// Assert both connections' results and round counts.
const std = @import("std");
const epoll = @import("lib/epoll.zig");

z_fn fetch(id: u32) anyerror!u32 {
    @yield();
    if (id > 5) return error.TooBig;
    return id * 2;
}

z_fn handler(id: u32) u32 {
    var r: u32 = z_call fetch(id) catch 0; // error fallback
    r *= 1; // var needs one mutation (Zig semantics)
    @yield();
    return r;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const F = @TypeOf(try @spawn(alloc, handler, .{0}));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, handler, .{3}); // fetch(3)=6
    tasks[1] = try @spawn(alloc, handler, .{9}); // fetch(9) errors -> 0
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 1, .event = .writable },
    };
    // event dispatch (a switch simulation -- epoll event type handling)
    for (plan) |rs| {
        switch (rs.event) {
            .readable => {},
            .writable => {},
            .timer => {},
            .shutdown => {},
        }
    }
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // handler: one z_call suspend plus one @yield -> completion round = readiness round + 2
    if (rounds != 3) std.debug.panic("epoll-errors: rounds want 3, got {d}", .{rounds});
    if (tasks[0].result != 6) std.debug.panic("epoll-errors: c0 want 6, got {d}", .{tasks[0].result});
    if (tasks[1].result != 0) std.debug.panic("epoll-errors: c1 want 0(fallback), got {d}", .{tasks[1].result});
    if (sig[0] != 1 or sig[1] != 1) std.debug.panic("epoll-errors: not all done", .{});
}