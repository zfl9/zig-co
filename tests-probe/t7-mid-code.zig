// T7a 段间代码：comp 双 z_call，z_call 之间普通代码（data 内联：全局读写＋段内 def-use）。
// mid 段语义：z_call(i) done 后执行一次；yield 多次不重跑；resume 从挂起 z_call 恢复
// 后跑剩余链（含后续 mid）。pre0（首 z_call 前代码）只在首驱执行。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = g + 1; // A 首段
    _ = @yield();
    g = g + 10; // A 尾段（done 后 mid 才跑）
}

z_fn leafB() void {
    g = g + 100; // B 首段
    _ = @yield();
    g = g + 1000; // B 尾段
}

z_fn comp() void {
    const pre = g + 1; // pre0：首驱执行一次
    g = pre; // g 变 1（若 main 已置 41 → 42）
    z_call leafA();
    // mid(0)：leafA done 后执行（g = 1+10+1 = 12？依序推）
    const m = g + 1; // 段内 def（仅本段用）
    g = m; // 12 → g = 13
    z_call leafB();
    g = g + 1; // tail：leafB done 后
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 40;
    const t = try @spawn(gpa.allocator(), comp, .{});
    // spawn 首驱：pre0 (40+1=41) → leafA 首段 (42) → yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, .{});
    // resume: leafA 尾段 (52) done → mid(0) (52+1=53) → leafB 首段 (153) → yield
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 153) return error.WrongSeg2;
    @resume(t, .{});
    // resume: leafB 尾段 (1153) done → tail (1154) → comp done
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1154) return error.WrongSeg3;
    // 二次 resume 已终态——不再驱动（配对纪律），到此为止。
}
