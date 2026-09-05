// 边界普查 bnd-panic-parity：z_fn 内 @panic 与普通 fn 内 @panic 行为一致性。
// 期望（flatten 现状）：REJECT（panic/unreach 形状进 deny-list，整函数 TODO）——
// 只钉"拒绝得响亮"，CRASH/RUNFAIL 以外皆可接受，RUNFAIL（编过跑挂）同样是有效地图信息。
// 目标（keep-body）：与 plain-fn-panic 同为 fatal noreturn（进程终止）；本探针届时改
// 子进程退出码比对 harness（panic 不可 RUN=PASS），现阶段只收 REJECT。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn comp() u32 {
    _ = @yield();
    @panic("boom");
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    return error.ShouldHavePanicked;
}
