// 边界普查 bnd-defer-suspend：defer 体内 @yield（窄拒绝候选）。
// 结论（2026-09-05）：AstGen 门拒收（@yield inside defer or errdefer，12:13 精确定位）。
// 根因注记：Sema 深度计数对此形无能为力（defer 体首遍分析恒在深度 0，重分析只在退出点；
// errdefer 无静态错误出口时根本无重分析）——门只能在 AstGen（语法作用域级）才完备。
// 本探针转为永久拒绝锚点（定位＋文案回归用）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    defer {
        _ = @yield();
    }
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    z_call leaf(1);
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
