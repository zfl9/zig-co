const std = @import("std");
// 匿名 tuple 元素读取跨挂起：t[0] 读取 5、挂起后 t[0] 仍为常量元组值 →
// 快照语义一致，期望 5005。
z_fn job() u32 {
    const t = .{ @as(u32, 5), @as(u32, 9) };
    const v = t[0];
    @yield();
    const result = v * 1000 + t[0];
    if (result != 5005) @panic("tuple anon index cross-suspend violated");
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 5005) @panic("wrong result");
}
