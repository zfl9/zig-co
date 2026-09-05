// 边界普查 bnd-errdefer-suspend：errdefer 体内 @yield（窄拒绝候选）。
// 结论（2026-09-05）：AstGen 门拒收（@yield inside defer or errdefer，11:13 精确定位）——
// 此形 Sema 侧永不可见（无静态错误出口→无重分析→首遍深度 0 漏网），根治只能在 AstGen。
// 本探针转为永久拒绝锚点。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) error{Boom}!void {
    errdefer {
        _ = @yield();
    }
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    z_call leaf(1) catch {};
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
