const std = @import("std");
// V68 匿名 struct 字段快照读跨挂起 —— 期望编译拒绝（snapshot violation）。
//
// 匿名 struct 类型声明期不可解（zirTypeInstLazy），无法值入提升槽。
// 守卫链识别 .alloc_mut（V68 扩展）后优雅拒绝，拒绝是终态。
//
// 修复历史：V68 修复 zChainRootKind/zChainStackLocalRoot 扩展到 .alloc_mut，
// 以及 zReloadZCallResults inst_map start 偏移错位修复。
z_fn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
