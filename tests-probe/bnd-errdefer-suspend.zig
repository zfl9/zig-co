// 边界普查 bnd-errdefer-suspend：errdefer 体内 @yield（窄拒绝候选）。
// 证据链（2026-09-05）：Sema 全放行（显式 error 集 OK——推断集另有门；errdefer 体内 @yield 无门；
// catch 可接 z_call）；拒点只在 pass（整函数干净 TODO）。
// 结论：step-1 带 Sema 侧窄拒绝门（defer/errdefer 体内 suspend 一律 clean-error，见 step-1 计划文档）。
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
