const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};
var cleaned: bool = false;
zfn faily() anyerror!u32 {
    _ = @yield();
    return error.Boom;
}
zfn worker() anyerror!u32 {
    errdefer cleaned = true;
    const v = try zcall faily();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    const r = task.state.done catch 0;
    if (r != 0 or !cleaned) return error.SnapshotViolation;
}
