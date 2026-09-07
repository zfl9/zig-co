// z_call 子 actor 非 void R（结果 use 紧后段）：comp 调 leafR() u32，zres 槽
// 存结果，done 后 load 供尾段 v+100。验证 zres 槽＋marker→load remap。
// 期望：链接成功，RUN=0；done payload == 111。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafR() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return g; // leaf 非 void R 已支持（l2b-r-done）
}

z_fn comp() u32 {
    const v = z_call leafR(); // 非 void 子 actor：结果 use 在紧后段（尾段）
    return v + 100;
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
        .done => |x| {
            if (x != 111) return error.BadRes; // (1+10)+100
        },
        else => return error.NotDone,
    }
}
