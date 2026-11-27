const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple events alternating @yield x3 plus zcall x2 plus defer/errdefer
// Verifies defer/errdefer interleaving with multi-segment reload (defer-yield-cross has only a single defer).
// (2026-09-03 correction: an earlier assertion had want 135 by misreading defer semantics -- return
// evaluates its
// operands first and the defer runs afterwards, so a defer writing a local cannot change the
// already-determined return value -> 35 is correct.
// Whether the defer actually ran is witnessed through a global sink: on normal completion the defer
// always runs and the errdefer does not.)
var defer_sink: u32 = 0;
var errdefer_sink: u32 = 0;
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
    var sum: u32 = 0;
    defer defer_sink += 100;
    const a = zcall leaf(1);
    sum += a;
    _ = zcall yield_leaf();
    errdefer errdefer_sink += 1000;
    const b = zcall leaf(2);
    sum += b;
    _ = zcall yield_leaf();
    sum += 10;
    _ = zcall yield_leaf();
    sum += 20;
    return sum;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    // leaf 1->2, leaf 2->3: sum=0+2=2 yield, +3=5 yield, +10=15 yield,
    // +20=35; after return evaluates 35 the defer runs (sink=100) and the errdefer does not.
    if (task.state.done != 35) return error.MixedDeferFail;
    if (defer_sink != 100) return error.MixedDeferNotExecuted;
    if (errdefer_sink != 0) return error.MixedErrdeferWronglyExecuted;
    std.debug.print("ok mixed-yield-zcall-defer: 35 + defer100/errdefer0\n", .{});
}
