// T3c 嵌套 compositor 含段尾代码：outer z_call inner(comp) z_call leaf；inner/outer 各有尾代码 g=5/6。
// 可观测：leaf 双 yield；main 三次 resume 逐步下沉/上浮，全局 g 追踪段序。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leaf() void {
    g = 1;
    _ = @yield();
    g = 3;
    _ = @yield();
}

z_fn inner() void {
    z_call leaf();
    g = 5;
}

z_fn outer() void {
    z_call inner();
    g = 6;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), outer, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    if (g != 3) return error.WrongSeg2; // leaf 二段
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    if (g != 6) return error.WrongSeg3; // 全链完成：leaf done → inner 尾 → outer 尾
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
