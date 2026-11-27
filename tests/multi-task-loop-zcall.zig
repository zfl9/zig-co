const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Two tasks alternate, each running a zcall inside a loop whose call argument is the loop
// counter, so every round's argument is a value the previous segment defined and the resume edge
// has to carry. Expect a=sum(1..20), b=sum(11..30): different ranges, which is what verifies the
// frame reads of the loop-head parameter.
zfn leaf(v: u32) u32 {
    @yield();
    return v;
}
zfn worker_a(n1: u32, n2: u32) u32 {
    var i: u32 = n1;
    var acc: u32 = 0;
    while (i <= n2) : (i += 1) {
        const r = zcall leaf(i);
        acc += r;
    }
    return acc;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t_a = try @spawn(alloc, worker_a, .{ 1, 20 });
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, worker_a, .{ 11, 30 });
    defer t_b.free(alloc);
    // NOTE: interleaved driving via done-flags (resume signals are gone).
    var done_a = false;
    var done_b = false;
    var round: usize = 0;
    while (!done_a or !done_b) {
        if (t_a.state == .yielded) @resume(t_a, {});
        if (t_a.state == .done) done_a = true;
        if (t_b.state == .yielded) @resume(t_b, {});
        if (t_b.state == .done) done_b = true;
        round += 1;
        if (round > 500) return error.TooManyRounds;
    }
    var ea: u32 = 0;
    var eb: u32 = 0;
    var i: u32 = 1;
    while (i <= 20) : (i += 1) ea += i;
    i = 11;
    while (i <= 30) : (i += 1) eb += i;
    if (t_a.state.done != ea) return error.RaMismatch;
    if (t_b.state.done != eb) return error.RbMismatch;
    std.debug.print("a:{d} b:{d}\n", .{ t_a.state.done, t_b.state.done });
}
