// 边界普查 bnd-defer-suspend：defer 体内 @yield（窄拒绝候选）。
// 证据（2026-09-05 跑验）：无任何层设防——Sema 放行，pass 照常展开，编过且运行；
// 效果＝defer 内 @yield 化作第 2 次挂起（suspend 计数 1→2），main 只 resume 一次即查 done →
// error.NotDone 响亮失败（运行期断言级，无静默错码，但语义含糊）。
// 结论：step-1 带 Sema 侧窄拒绝门（一劳永逸，见 step-1 计划文档），本探针届时翻为 clean-error 断言。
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
