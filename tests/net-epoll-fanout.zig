// epoll event-loop test 4: fan-out aggregation (various Zig idioms) -- a struct aggregator plus
// pointer parameters (the handler accumulates straight into a main stack variable, dereferencing
// across a suspend), an enum
// event label, switch dispatch, a zcall chain. Assert the accumulated value and the total round count.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const epoll = @import("lib/epoll.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Agg = struct {
    total: u32 = 0,
    n: u32 = 0,

    fn add(self: *Agg, v: u32) void {
        self.total += v;
        self.n += 1;
    }
};

zfn seg(id: u32) u32 {
    _ = @yield();
    return id * 10;
}

// pointer parameter: out points at the scheduler's accumulator (dereferenced across a suspend --
// supported by params frame-slotting)
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn w(id: u32, out: *Agg) u32 {
    const v = zcall seg(id);
    out.add(v); // aggregate before the suspend
    _ = zcall yield_leaf();
    out.add(v + 1); // aggregate again after the suspend (a pointer read across a suspend)
    return v;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    var agg: Agg = .{};
    const t0 = try @spawn(alloc, w, .{ 1, &agg });
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, w, .{ 2, &agg });
    defer t1.free(alloc);
    var sig: [2]u8 = .{ 0, 0 };
    const plan = [_]epoll.ReadySpec{
        .{ .fd = 0, .round = 1, .event = .readable },
        .{ .fd = 1, .round = 2, .event = .readable },
    };
    // Inline dispatch, unrolled per task (two suspensions each: zcall + yield).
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
        if (rounds >= 10) break;
    }
    // w's suspend sequence: zcall (once) + @yield (once) -> completion round = readiness round + 2
    if (rounds != 4) return error.RoundsWant4;
    // w1: v=10; +10 before the suspend, +11 after -> 21; w2: v=20 -> 21+22=43? (20+21=41)
    // total = 10+11 + 20+21 = 62
    if (agg.total != 62) return error.TotalWant62;
    if (agg.n != 4) return error.NWant4;
    if (!std.mem.eql(u8, plan[0].event.label(), "R")) return error.LabelMismatch;
    if (!std.mem.eql(u8, plan[1].event.label(), "R")) return error.LabelMismatch2;
    if (sig[0] != 1 or sig[1] != 1) return error.NotAllDone;
}
