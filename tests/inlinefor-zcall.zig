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
zfn worker(base: u32) u32 {
    var acc: u32 = base;
    inline for ([_]u32{ 1, 2, 3 }) |c| {
        acc += c;
    }
    const r = zcall leaf(acc);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{@as(u32, 10)});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 16) return error.Want16;
}
