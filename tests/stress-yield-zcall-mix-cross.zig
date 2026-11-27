const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Stress: @yield x5 alternating with zcall x5 (a deep frame chain plus multiple children slots).
// s is passed as the argument to leaf(s)=s+1 -> exponential growth 0->1->3->7->15->31.
// (2026-09-03 correction: an earlier assertion had want 5 by mistake -- assuming leaf always adds 1;
// in fact s is passed to leaf as an argument and leaf(s)=s+1, so s doubles and adds one each time.
// The behavior was always correct.)
zfn leaf(x: u32) u32 {
    // Z instruction required of a zfn body (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    var s: u32 = 0;
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    return s;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 31) return error.StressMixFail;
    std.debug.print("ok stress-yield-zcall-mix: 31\n", .{});
}
