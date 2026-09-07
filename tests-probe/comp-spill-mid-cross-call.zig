// locals spill 切片1：mid 段（seg1）def y 跨 1 个 z_call 存活 → 尾段 use。
// y=g*2 在 leafA done 后定义（g=11 → y=22）；leafB(100) 带参再 yield 一次；
// return y+g 读跨段旧值：22+1111=1133。
// 期望：链接成功，RUN=0（done payload == 1133）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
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
z_fn comp() u32 {
    z_call leafA(); // g: 1 → 11
    const y = g * 2; // seg1 def y=22（use 在尾段）
    z_call leafB(100); // g: 111 → 1111
    return y + g; // 22+1111=1133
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
    if (g != 111) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1133) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
