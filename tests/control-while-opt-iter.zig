const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn step(v: u32) u32 { _ = @yield(); return v + 1; }
z_fn worker() u32 {
    var it: ?u32 = 0;
    var hops: u32 = 0;
    while (it) |cur| {
        hops += 1;
        it = if (cur >= 4) null else z_call step(cur);
    }
    return hops;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) return error.Want5;
}
