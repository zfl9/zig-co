const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Multiple events alternating @yield x3 plus z_call x2 plus defer/errdefer
// Verifies defer/errdefer interleaving with multi-segment reload (defer-yield-cross has only a single defer).
// (2026-09-03 correction: an earlier assertion had want 135 by misreading defer semantics -- return
// evaluates its
// operands first and the defer runs afterwards, so a defer writing a local cannot change the
// already-determined return value -> 35 is correct.
// Whether the defer actually ran is witnessed through a global sink: on normal completion the defer
// always runs and the errdefer does not.)
var defer_sink: u32 = 0;
var errdefer_sink: u32 = 0;
z_fn leaf(x: u32) u32 {
    // Pseudo-instruction required of a z_fn body (this helper is the chain's leaf).
    _ = @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var sum: u32 = 0;
    defer defer_sink += 100;
    const a = z_call leaf(1);
    sum += a;
    _ = z_call yield_leaf();
    errdefer errdefer_sink += 1000;
    const b = z_call leaf(2);
    sum += b;
    _ = z_call yield_leaf();
    sum += 10;
    _ = z_call yield_leaf();
    sum += 20;
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    // leaf 1->2, leaf 2->3: sum=0+2=2 yield, +3=5 yield, +10=15 yield,
    // +20=35; after return evaluates 35 the defer runs (sink=100) and the errdefer does not.
    if (rt.state.done != 35) return error.MixedDeferFail;
    if (defer_sink != 100) return error.MixedDeferNotExecuted;
    if (errdefer_sink != 0) return error.MixedErrdeferWronglyExecuted;
    std.debug.print("ok mixed-yield-zcall-defer: 35 + defer100/errdefer0\n", .{});
}
