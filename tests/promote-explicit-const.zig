const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// explicit-type const: a zcall result across a suspend
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
zfn worker() u32 {
    const a: u32 = zcall leaf(1);
    const b: u32 = zcall leaf(2);
    return a + b;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    // Two suspensions; drive exactly to completion (signals are gone).
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 30) return error.ValueMismatch;
}
