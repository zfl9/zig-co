// An if-capture `|v|` whose payload is the z_call argument, plus an `orelse` on the same optional
// after the suspend point: the capture is not a formal parameter, so its argument slot has to be read
// back on the far side of the continuation label. Expect 6+100 + 6 = 112.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
z_fn worker(n: ?u32) u32 {
    var r: u32 = 0;
    if (n) |v| {
        r = z_call leaf(v);
    } else {
        r = 9;
    }
    const w = n orelse 3;
    return r + w;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 6)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 112) return error.Want112;
}
