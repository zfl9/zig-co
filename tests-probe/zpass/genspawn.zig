// 期望：Sema 通过（泛型双实例）→ TODO (LLVM)（泛型实例 Sema 未记 R，leaf 门跳过，L2b；正确跳过）。
// 注意：comptime 参数须随 tuple positional 实传（`gen(u32)` 单参具现上游亦拒，见 genrule）。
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
