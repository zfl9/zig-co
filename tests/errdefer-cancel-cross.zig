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
    const rt = try @spawn(alloc, worker, .{});
    defer rt.free(alloc);
    while (rt.state == .yielded) @resume(rt, .{});
    const r = rt.state.done catch 0;
    if (r != 0 or !cleaned) return error.SnapshotViolation;
}
