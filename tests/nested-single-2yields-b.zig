const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn child(x: u32) u32 {
    _ = @yield();
    _ = @yield();
    return x * 2;
}
z_fn parent() u32 {
    const r = z_call child(21);
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 43) return error.ValueMismatch;
}
