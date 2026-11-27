const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Stress: a combined scenario -- 3 tasks alternating, each looping 30 rounds internally over
// { zcall + @yield + acc frame-slot update }, close to a real event loop.
// Expect: a=sum(1..30)*1, b=*2, c=*3 (verified in main with an ordinary loop using the same formula).
zfn leaf(v: u32) u32 {
    @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn worker_a(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = zcall leaf(i + 1);
        _ = zcall yield_leaf();
        acc += r;
    }
    return acc;
}
zfn worker_b(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = zcall leaf(i + 1);
        _ = zcall yield_leaf();
        _ = zcall yield_leaf();
        acc += r * 2;
    }
    return acc;
}
zfn worker_c(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        _ = zcall yield_leaf();
        const r = zcall leaf(i + 1);
        acc += r * 3;
    }
    return acc;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const n: u32 = 30;
    const t_a = try @spawn(alloc, worker_a, .{n});
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, worker_b, .{n});
    defer t_b.free(alloc);
    const t_c = try @spawn(alloc, worker_c, .{n});
    defer t_c.free(alloc);
    var done_a = false;
    var done_b = false;
    var done_c = false;
    var round: usize = 0;
    while (!done_a or !done_b or !done_c) {
        if (!done_a) {
            if (t_a.state == .yielded) @resume(t_a, {});
            if (t_a.state == .done) done_a = true;
        }
        if (!done_b) {
            if (t_b.state == .yielded) @resume(t_b, {});
            if (t_b.state == .done) done_b = true;
        }
        if (!done_c) {
            if (t_c.state == .yielded) @resume(t_c, {});
            if (t_c.state == .done) done_c = true;
        }
        round += 1;
        if (round > 500) return error.TooManyRounds;
    }
    var ea: u32 = 0;
    var eb: u32 = 0;
    var ec: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        ea += i + 1;
        eb += (i + 1) * 2;
        ec += (i + 1) * 3;
    }
    if (t_a.state.done != ea) return error.RaMismatch;
    if (t_b.state.done != eb) return error.RbMismatch;
    if (t_c.state.done != ec) return error.RcMismatch;
    std.debug.print("t:ok\n", .{});
}
