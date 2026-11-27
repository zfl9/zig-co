const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Deeply nested 5-level zcall with @yield at each level (verifies deep call-stack propagation and
// the PerThread frame chain)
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
zfn l4(x: u32) u32 {
    const r = zcall leaf(x);
    _ = zcall yield_leaf();
    return r;
}
zfn l3(x: u32) u32 {
    const r = zcall l4(x);
    _ = zcall yield_leaf();
    return r;
}
zfn l2(x: u32) u32 {
    const r = zcall l3(x);
    _ = zcall yield_leaf();
    return r;
}
zfn l1(x: u32) u32 {
    const r = zcall l2(x);
    _ = zcall yield_leaf();
    return r;
}
zfn worker(x: u32) u32 {
    const r = zcall l1(x);
    _ = zcall yield_leaf();
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), worker, .{5});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.FiveLevelFail;
}
