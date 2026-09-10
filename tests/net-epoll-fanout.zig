// epoll event-loop test 4: fan-out aggregation (various Zig idioms) -- a struct aggregator plus
// pointer parameters (the handler accumulates straight into a main stack variable, dereferencing
// across a suspend), an enum
// event label, switch dispatch, a z_call chain. Assert the accumulated value and the total round count.
const std = @import("std");
const epoll = @import("lib/epoll.zig");

const Agg = struct {
    total: u32 = 0,
    n: u32 = 0,

    fn add(self: *Agg, v: u32) void {
        self.total += v;
        self.n += 1;
    }
};

z_fn seg(id: u32) u32 {
    @yield();
    return id * 10;
}

// pointer parameter: out points at the scheduler's accumulator (dereferenced across a suspend --
// supported by params frame-slotting)
z_fn w(id: u32, out: *Agg) u32 {
    const v = z_call seg(id);
    out.add(v); // aggregate before the suspend
    @yield();
    out.add(v + 1); // aggregate again after the suspend (a pointer read across a suspend)
    return v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    var agg: Agg = .{};
    const F = @TypeOf(try @spawn(alloc, w, .{ 0, &agg }));
    var tasks: [2]F = undefined;
    var sig: [2]u8 = .{ 0, 0 };
    tasks[0] = try @spawn(alloc, w, .{ 1, &agg });
    tasks[1] = try @spawn(alloc, w, .{ 2, &agg });
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
    };
    const rounds = epoll.pollTasks(F, &tasks, &sig, &plan, 10);
    // w's suspend sequence: z_call (once) + @yield (once) -> completion round = readiness round + 2
    if (rounds != 4) std.debug.panic("epoll-fanout: rounds want 4, got {d}", .{rounds});
    // w1: v=10; +10 before the suspend, +11 after -> 21; w2: v=20 -> 21+22=43? (20+21=41)
    // total = 10+11 + 20+21 = 62
    if (agg.total != 62) std.debug.panic("epoll-fanout: total want 62, got {d}", .{agg.total});
    if (agg.n != 4) std.debug.panic("epoll-fanout: n want 4, got {d}", .{agg.n});
    if (!std.mem.eql(u8, plan[0].event.label(), "R")) std.debug.panic("label mismatch", .{});
    if (!std.mem.eql(u8, plan[1].event.label(), "R")) std.debug.panic("label mismatch2", .{});
    if (sig[0] != 1 or sig[1] != 1) std.debug.panic("epoll-fanout: not all done", .{});
}