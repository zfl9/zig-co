// comp 非 void R（双 z_call）：comp 返回 u32，两次 yield 恢复后 done payload。
// 验证非 void R 与多段链共存：每条驱动/resume 链尾都 store result。
// 数值：g=5 → pre0: g=6 → leafA 首: g=7 yield → leafA 尾: g=17 → mid: m=34,
// g=34 → leafB 首: g=134 yield → leafB 尾: g=1134 → 尾段 return g+7=1141。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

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

z_fn comp() u32 {
    const pre = g + 1; // pre0
    g = pre;
    z_call leafA();
    const m = g * 2; // mid(0)
    g = m;
    z_call leafB();
    return g + 7; // 尾段：值 = 尾段 def (add)
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 5;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 7) return error.WrongSeg1; // pre0 6 + leafA 首 1
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA 尾: 17; mid: m=34, g=34; leafB 首: 134
    if (g != 134) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            // leafB 尾: 1134; 尾段: g+7=1141
            if (v != 1141) return error.BadRes;
        },
        else => return error.NotDone,
    }
    if (g != 1134) return error.WrongSeg3;
}
