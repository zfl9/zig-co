// comp 非 void R：comp 返回 u32（含 z_call void 子 actor）。spawn 首驱 yield →
// resume 后 done 带 payload == g+41。验证 result 指针预合成＋各链尾 store。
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

z_fn comp() u32 {
    z_call leafA();
    return g + 41;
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
        .done => |v| {
            if (v != 52) return error.BadRes; // 1+10+41
        },
        else => return error.NotDone,
    }
}
