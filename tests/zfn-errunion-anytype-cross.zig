const std = @import("std");
// errunion anytype 多实例：z_fn f(x: anytype) !T 内 try mayFail(x) 后
// @yield 再 return，双实例 u32 vs []const u8，验证 errunion 提升与 dedup
// （V84 修：泛型模板声明期 ret_ty=poison 时 z_user_ret_ty 直接存 poison，
// 实例化点重求值——不再对 poison 调 zigTypeTag 崩）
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
