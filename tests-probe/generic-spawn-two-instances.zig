// 期望：链接成功，RUN=0（双实例 spawn；实例 R 经 generic_owner 三级回退，T1）。
// 注意：comptime 参数须随 tuple positional 实传（`gen(u32)` 单参具现上游亦拒，见 anchor-generic-positional-args）。
const std = @import("std");

z_fn gen(comptime T: type, v: T) void {
    _ = v;
    @yield();
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t1 = try @spawn(gpa.allocator(), gen, .{ u32, @as(u32, 1) });
    const t2 = try @spawn(gpa.allocator(), gen, .{ i64, @as(i64, 2) });
    _ = .{ t1, t2 };
}
