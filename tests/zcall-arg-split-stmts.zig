const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
fn ordinary_fn(c: *u32, x: u32) u32 {
    c.* += x;
    return c.*;
}
zfn worker() u32 {
    var n: u32 = 0;
    const r = zcall leaf(5);
    const r1 = ordinary_fn(&n, r);
    return r1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) return error.Want5;
}
