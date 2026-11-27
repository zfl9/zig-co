const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Two tasks alternating, each with zcall + @yield + debug.print inside a zfn loop (printing
// changes the stack shape -- the pinned "loop-head reserved slot polluted by the stderr writer"
// scenario). The call argument is the loop state, so its slot is read on the far side of the
// continuation label. Expect t_a=t_b=465.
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
zfn worker(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = zcall leaf(i + 1);
        _ = zcall yield_leaf();
        acc += r;
        std.debug.print("w i={d} acc={d}\n", .{ i, acc });
    }
    return acc;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const n: u32 = 30;
    const t_a = try @spawn(alloc, worker, .{n});
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, worker, .{n});
    defer t_b.free(alloc);
    var done_a = false;
    var done_b = false;
    var round: usize = 0;
    while (!done_a or !done_b) {
        if (!done_a) {
            if (t_a.state == .yielded) @resume(t_a, {});
            if (t_a.state == .done) done_a = true;
        }
        if (!done_b) {
            if (t_b.state == .yielded) @resume(t_b, {});
            if (t_b.state == .done) done_b = true;
        }
        round += 1;
        if (round > 200) return error.TooManyRounds;
    }
    if (t_a.state.done != 465 or t_b.state.done != 465) return error.ValueMismatch;
    std.debug.print("t_a={d} t_b={d}\n", .{ t_a.state.done, t_b.state.done });
}
