const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Axis probe: same shape as tests-bug/task-alloc-count.zig but with a literal
// allocator and no `catch return` on the spawn. Isolates "global vtable allocator +
// error path" from the drive (resume) side.
z_fn worker(n: u32) u32 {
    _ = @yield();
    return n + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{41});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 42) return error.ValueMismatch;
}
