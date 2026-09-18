const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf_a(v: u32) u32 {
    _ = @yield();
    return v + 1;
}
z_fn leaf_b(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
z_fn parent() u32 {
    var acc: u32 = 100;
    acc += z_call leaf_a(10);
    acc += z_call leaf_b(20);
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    // NOTE: two z_call sites (multi-site compositors NYI); migrates as-is.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 151) return error.ValueMismatch;
}
