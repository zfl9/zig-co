const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A void-returning zcall as a statement (no result binding; control against zcall-discard's u32 discard)
zfn leaf() void {
    _ = @yield();
    std.debug.print("L", .{});
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    zcall leaf();
    _ = zcall yield_leaf();
    std.debug.print("W", .{});
    return 3;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // leaf suspends -> leaf prints L on completion, worker suspends -> worker prints
    // W on completion. Drive exactly to completion (signals are gone).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 3) return error.ValueMismatch;
}
