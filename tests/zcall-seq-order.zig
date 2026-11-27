const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An explicit-type var defined after a zcall and used across a suspend -- the value must be
// correct (frame-slot promotion)
zfn leaf(x: u32) u32 {
    // Z instruction required of a zfn body (this helper is the chain's leaf).
    _ = @yield();
    return x * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    var y: u32 = 0;
    const r = zcall leaf(10);
    y = r + 1;
    _ = zcall yield_leaf();
    return y;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // One suspension (the sync leaf consumes none); drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 21) return error.ValueMismatch;
}
// Regression pin: the registration order of a var/const defined after a zcall and a cross-suspend chain
