// T7b-2 z_call 实参引用紧前段 def（同窗口放行）：mid(0) 段内算出的值作 z_call(1)
// 实参。验证：①setup 链实参 remap 到本链紧前段 clone（值 = 当轮 mid 结果）；
// ②重调链（resume_1）不重跑 mid(0)，实参走子帧 param 槽 load 回传（= 首驱存值）。
// 数值推演：g=40 → pre0: pre=41, g=41 → leafA 首 g=42 yield →
// leafA 尾 g=52 → mid: m=152 → leafB(152) 首: g=204 yield →
// leafB 尾: g=1204 → tail: g=1205 done。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() void {
    const pre = g + 1;
    g = pre;
    z_call leafA();
    const m = g + 100; // mid(0)：紧前段 def，作 z_call(1) 实参
    z_call leafB(m);
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 40;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 42) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    if (g != 204) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 1205) return error.WrongSeg3;
}
