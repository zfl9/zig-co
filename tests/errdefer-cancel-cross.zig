const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};
var cleaned: bool = false;
z_fn faily() anyerror!u32 {
    _ = @yield();
    return error.Boom;
}
z_fn worker() anyerror!u32 {
    errdefer cleaned = true;
    const v = try z_call faily();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const r = rt.state.done catch 0;
    if (r != 0 or !cleaned) return error.SnapshotViolation;
}
