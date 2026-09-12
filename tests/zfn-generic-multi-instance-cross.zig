// Multiple distinct instances of one generic z_fn under a single ResultType.
// R is constant (u32) while T varies, so each instantiation keeps its own frame
// and signature yet all agree with the gate. Coverage: per-instance registration +
// comptime_args dedup across instances.
const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Multiple instantiations of a generic z_fn dedup (comptime_args layout plus binding)
z_fn gen(comptime T: type, v: T) u32 {
    _ = @yield();
    return @as(u32, @intCast(v));
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa_alloc = gpa.allocator();
    const r1 = try @spawn(gpa_alloc, gen, .{ u32, @as(u32, 42) });
    while (r1.state == .yielded) @resume(r1, .{});
    if (r1.state.done != 42) return error.U32Want42;
    const r2 = try @spawn(gpa_alloc, gen, .{ u8, @as(u8, 30) });
    while (r2.state == .yielded) @resume(r2, .{});
    if (r2.state.done != 30) return error.U8Want30;
}
