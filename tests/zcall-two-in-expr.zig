const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: two z_calls in a single expression (const x = zcall f(1) + zcall g(2))
zfn f(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn g(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    const x = zcall f(1) + zcall g(2);
    _ = zcall yield_leaf();
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Three suspensions; drive exactly to completion (signals are gone).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 112) return error.ValueMismatch;
}
