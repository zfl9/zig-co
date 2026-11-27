const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf() u32 {
    _ = @yield();
    return 3;
}
zfn worker() u32 {
    var x: u32 = 10;
    const p: *u32 = &x;
    _ = zcall leaf();
    p.* += 5;
    return x;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 15) return error.Want15;
}
