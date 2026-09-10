const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn child() u32 {
    _ = @yield();
    return 5;
}
// NOTE: single-z_call form (mix): x still crosses child's suspension, which is the
// crossing-local shape under test.
z_fn parent() u32 {
    var x: u32 = 1;
    const a = z_call child();
    x += a; // x is defined in segment 0 and used in interval 1 (crossing)
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.ValueMismatch;
}
