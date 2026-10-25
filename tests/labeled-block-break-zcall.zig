const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 4;
}
z_fn worker(n: u32) u32 {
    const r: u32 = blk: {
        if (n == 0) break :blk 99;
        break :blk z_call leaf(n);
    };
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 3)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 13) return error.Want13;
}
