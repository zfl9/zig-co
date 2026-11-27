const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: zcall inside a while loop (two iterations, each suspending in the zcall)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        acc += zcall leaf(i + 1);
        _ = zcall yield_leaf();
    }
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Drive exactly to completion (signals are gone; re-driving done is UB).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 3) return error.Want3;
}
