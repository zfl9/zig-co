const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Three-level nesting: root -> mid -> leaf, with two suspend points in leaf
z_fn leaf(v: u32) u32 {
    _ = @yield();
    _ = @yield();
    return v * 2;
}
z_fn mid() u32 {
    const a = z_call leaf(21);
    return a + 1;
}
z_fn root() u32 {
    const b = z_call mid();
    return b + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, root, .{});
    // 2 yields in the leaf, 2 drives (the spawn runs to the first yield).
    var n: u32 = 0;
    while (rt.state == .yielded) {
        @resume(rt, .{});
        n += 1;
    }
    std.debug.print("resumes={d}\n", .{n});
    if (n != 2) return error.ResumeCountMismatch;
    if (rt.state.done != 44) return error.ValueMismatch;
}
