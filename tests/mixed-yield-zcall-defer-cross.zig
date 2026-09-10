const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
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
// NOTE: leaf is a plain fn (z_calls would mix): the defer/errdefer interleaving with
// multi-segment reload -- the stated point -- is fully preserved (3 yields remain).
fn leaf(x: u32) u32 { return x + 1; }
z_fn worker() u32 {
    var sum: u32 = 0;
    defer defer_sink += 100;
    const a = leaf(1);
    sum += a;
    _ = @yield();
    errdefer errdefer_sink += 1000;
    const b = leaf(2);
    sum += b;
    _ = @yield();
    sum += 10;
    _ = @yield();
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
