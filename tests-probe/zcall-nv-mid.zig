// z_call 非 void R 结果在 mid 用＋第二 z_call＋comp 自身非 void R：zres 槽
// 逻辑 union（leafA u32 结果 → mid g=a*2）→ leafB 首驱覆盖前已读。
// 数值：g=1 → leafA 尾 11 → a=11, g=22 → leafB 首 122 yield → 尾 1122 done。
// 期望：链接成功，RUN=0；done payload == 1122。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafA() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g;
}

z_fn leafB() void {
    g = g + 100;
    _ = @yield();
    g = g + 1000;
}

z_fn comp() u32 {
    const a = z_call leafA(); // 非 void
    g = a * 2; // mid(0) 紧后段 use
    z_call leafB(); // 第二 z_call（void）
    return g; // 尾段（R 非 void：tail store）
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    // leafA 尾 11 → a=11 → g=22 → leafB 首 122
    if (g != 122) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            // leafB 尾 1122 → return g=1122
            if (v != 1122) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
