const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn callee(x: u32) u32 {
    _ = @yield(); // suspend 1
    _ = @yield(); // suspend 2
    return x + 1;
}
zfn caller() u32 {
    const r = zcall callee(41);
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, caller, .{});
    defer root.free(alloc);
    // 2 yields, 2 drives (re-driving a done task is UB).
    while (root.state == .yielded) @resume(root, .{});
    if (root.state.done != 42) return error.ValueMismatch;
}
