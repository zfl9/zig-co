// epoll event-loop test 3: error fallback -- when a connection's processing fails (zcall returns
// error.TooBig)
// catch falls back to 0 (an explicit var binding); a successful
// connection gets its value normally.
// Assert both connections' results and round counts.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const epoll = @import("lib/epoll.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn fetch(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 5) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn handler(id: u32) u32 {
    var r: u32 = zcall fetch(id) catch 0; // error fallback
    r *= 1; // var needs one mutation (Zig semantics)
    _ = zcall yield_leaf();
    return r;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t0 = try @spawn(alloc, handler, .{3}); // fetch(3)=6
    defer t0.free(alloc);
    const t1 = try @spawn(alloc, handler, .{9}); // fetch(9) errors -> 0
    defer t1.free(alloc);
    var sig: [2]u8 = .{ 0, 0 };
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
    // handler: one zcall suspend plus one @yield -> completion round = readiness round + 2
    if (rounds != 3) return error.RoundsWant3;
    if (t0.state.done != 6) return error.C0Want6;
    if (t1.state.done != 0) return error.C1WantFallback0;
    if (sig[0] != 1 or sig[1] != 1) return error.NotAllDone;
}
