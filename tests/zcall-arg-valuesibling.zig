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
fn ordinary_fn(x: u32, y: u32) u32 {
    return x + y;
}
zfn worker() u32 {
    var n: u32 = 0;
    n += 1;
    const r1 = ordinary_fn(n, zcall leaf(5));
    return r1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 6) return error.Want6;
}
