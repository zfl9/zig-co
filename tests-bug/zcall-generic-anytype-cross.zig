const std = @import("std");
// z_call on a generic z_fn has the same right as @spawn
// Any z_fn can be @spawn'ed and should also be callable through z_call; currently a generic z_call
// (anytype/comptime)
// is treated as a normal function by Sema (Sema.zig:1963/3048, z_fn_frame_ty does not include templates).
// This probe exposes that inconsistency in a minimal form: a generic leaf called through z_call.
z_fn genericAdd(a: anytype, b: anytype) @TypeOf(a + b) {
    return a + b;
}
z_fn worker() u32 {
    const v = z_call genericAdd(@as(u32, 3), @as(u32, 4));
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("zcall generic anytype fail");
}
