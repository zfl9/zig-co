const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A z_call result across a double suspend (nested promotion): const a first crosses the child
// z_call (mid) suspend,
// then crosses @yield -- the promotion mechanism must reload across multiple segments
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
z_fn mid() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    const a = z_call leaf(3); // suspend 1 (the leaf suspend is consumed by @spawn)
    const m = z_call mid(); // suspend 2 (the mid suspend is consumed)
    _ = z_call yield_leaf(); // suspend 3
    return a + m;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (rt.state.done != 11) return error.Want11;
}
