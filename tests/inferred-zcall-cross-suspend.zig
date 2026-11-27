const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// An inferred-type var binding a zcall result, used across a suspend: the replay layer already
// handles it
// (the replay garbage read that expect-fail once feared no longer occurs -- boundary reloads
// take over);
// this case verifies that the accumulation is correct after crossing two segments.
zfn leaf() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    var a = zcall leaf();
    a += 1;
    _ = zcall yield_leaf();
    return a;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Re-driving a done task is UB, so drive exactly to completion.
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.Want6;
    std.debug.print("ok {d}\n", .{task.state.done});
}
