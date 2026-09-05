// T7b 段间普通 call：comp 双 z_call，段代码含普通函数调用（带参＋返回值，
// 结果段内 def-use）。验证 call 的 Call extra 深拷＋remap（每链独立副本），
// 以及段内 call 结果 def 被后续段内指令 use 的 remap。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

fn plainAdd(a: u32, b: u32) u32 {
    return a + b;
}

fn plainNoop() void {}

z_fn leafA() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}

z_fn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() void {
    // pre0：普通调用（带参，结果即传即用不跨段）
    const a = plainAdd(5, 7); // 12
    g = a; // 12
    z_call leafA();
    // mid(0)：普通调用结果同段 def-use（m 只在段内用）
    const m = plainAdd(g, 1); // g=22 → 23
    g = m; // 23
    plainNoop(); // void call 死值
    const z = plainAdd(m, 100); // 123，z 只在本段用
    g = z; // 123
    z_call leafB();
    g = plainAdd(g, 1); // 尾段：call 结果直接用
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 12 + 1) return error.WrongSeg1; // 12 + leafA 首段 1
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA 尾 +10 → 23；mid: m=24, g=24, z=124, g=124；leafB 首 +100 → 224
    if (g != 224) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    // leafB 尾 +1000 → 1224；tail: g=1225
    if (g != 1225) return error.WrongSeg3;
}
