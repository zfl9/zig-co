const std = @import("std");
// errunion anytype multiple instantiations: inside z_fn f(x: anytype) !T, try mayFail(x) then
// @yield and return; two instantiations u32 versus []const u8 verify errunion promotion and dedup
// (V84 fix: when a generic template has ret_ty=poison at declaration time, z_user_ret_ty stores
// poison directly
// and re-evaluates at the instantiation point -- it no longer calls zigTypeTag on poison and crashes)
fn mayFail(x: anytype) !@TypeOf(x) {
    if (comptime @TypeOf(x) == u32) {
        if (x == 0) return error.Failed;
        return x * 2;
    } else {
        if (x.len == 0) return error.Failed;
        return x;
    }
}
z_fn worker(x: anytype) !@TypeOf(x) {
    const v = try mayFail(x);
    @yield();
    return v;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const r1 = try @spawn(a, worker, .{@as(u32, 21)});
    while (@resume(r1) == 0) {}
    if ((try r1.result) != 42) @panic("u32 errunion fail");
    const r2 = try @spawn(a, worker, .{@as([]const u8, "hi")});
    while (@resume(r2) == 0) {}
    const s = try r2.result;
    if (!std.mem.eql(u8, s, "hi")) @panic("str errunion fail");
}
