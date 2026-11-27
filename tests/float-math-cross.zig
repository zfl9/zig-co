const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = f64;
    pub const ResumeArg = struct {};
};
zfn leaf(f: f64) f64 {
    _ = @yield();
    return f / 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() f64 {
    var acc: f64 = 1.5;
    acc += zcall leaf(8.0);
    _ = zcall yield_leaf();
    acc *= 2.0;
    return acc;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (@abs(task.state.done - 11.0) > 0.001) return error.Want11;
}
