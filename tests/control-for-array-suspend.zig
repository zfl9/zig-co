// A for-loop over an array with a zcall per element, plus a yield_leaf for the bare suspension.
// The element is a loop capture, so the call site's argument is a value computed before the call site
// rather than a formal parameter: the child frame's argument slot is what carries it to the call
// on the far side of the continuation label. Expect sum(2*{1,2,3,4}) = 20.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    const arr = [_]u32{ 1, 2, 3, 4 };
    var acc: u32 = 0;
    for (arr) |x| {
        acc += zcall leaf(x);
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
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 20) return error.Want20;
}
