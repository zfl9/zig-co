const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
fn ordinary_fn(c: *u32, x: u32) u32 {
    c.* += x;
    return c.*;
}
zfn worker() u32 {
    var n: u32 = 0;
    const r = zcall leaf(5);
    const r1 = ordinary_fn(&n, r);
    return r1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5) return error.Want5;
}
