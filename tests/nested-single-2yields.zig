const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn child(x: u32) u32 {
    _ = @yield(); // suspend 1
    _ = @yield(); // suspend 2
    return x + 1;
}
z_fn parent() u32 {
    const r = z_call child(41);
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, parent, .{});
    // 2 yields, 2 drives (re-driving a done task is UB).
    while (root.state == .yielded) @resume(root, .{});
    if (root.state.done != 42) return error.ValueMismatch;
}
