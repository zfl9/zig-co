const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An explicit-type var defined after a z_call and used across a suspend -- the value must be
// correct (frame-slot promotion)
z_fn leaf(x: u32) u32 {
    // Pseudo-instruction required of a z_fn body (this helper is the chain's leaf).
    _ = @yield();
    return x * 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    var y: u32 = 0;
    const r = z_call leaf(10);
    y = r + 1;
    _ = z_call yield_leaf();
    return y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // One suspension (the sync leaf consumes none); drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 21) return error.ValueMismatch;
}
// Regression pin: the registration order of a var/const defined after a z_call and a cross-suspend chain
