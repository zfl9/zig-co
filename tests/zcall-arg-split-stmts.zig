const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
fn plain(c: *u32, x: u32) u32 {
    c.* += x;
    return c.*;
}
z_fn worker() u32 {
    var n: u32 = 0;
    const r = z_call leaf(5);
    const r1 = plain(&n, r);
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) return error.Want5;
}
