const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// New scenario (v48: a z_call yield-out also counts as a suspend, so the loop head refreshes): two
// tasks alternate,
// each with a z_call inside its loop (the child has @yield, yielding twice per round: child suspend
// plus resume).
// Expect: a=sum(1..20), b=sum(11..30) (different argument ranges -- verifying frame reads of the
// loop-head parameter).
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
z_fn worker_a(n1: u32, n2: u32) u32 {
    var i: u32 = n1;
    var acc: u32 = 0;
    while (i <= n2) : (i += 1) {
        const r = z_call leaf(i);
        acc += r;
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, worker_a, .{ 1, 20 });
    const rb = try @spawn(alloc, worker_a, .{ 11, 30 });
    // NOTE: interleaved driving via done-flags (resume signals are gone).
    var done_a = false;
    var done_b = false;
    var round: usize = 0;
    while (!done_a or !done_b) {
        if (ra.state == .yielded) @resume(ra, .{});
        if (ra.state == .done) done_a = true;
        if (rb.state == .yielded) @resume(rb, .{});
        if (rb.state == .done) done_b = true;
        round += 1;
        if (round > 500) return error.TooManyRounds;
    }
    var ea: u32 = 0;
    var eb: u32 = 0;
    var i: u32 = 1;
    while (i <= 20) : (i += 1) ea += i;
    i = 11;
    while (i <= 30) : (i += 1) eb += i;
    if (ra.state.done != ea) return error.RaMismatch;
    if (rb.state.done != eb) return error.RbMismatch;
    std.debug.print("a:{d} b:{d}\n", .{ ra.state.done, rb.state.done });
}