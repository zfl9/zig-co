// locals spill 切片1：seg0(pre0) def x 跨 2 个 z_call 存活 → 尾段 use。
// x=g+5 在 z_call 前定义；leafA/leafB 各 yield 一次；return x+g 读跨段旧值。
// 数值：x=5（g=0 时算）；leafA 尾 g=11；leafB 尾 g=1111；结果 1116。
// 期望：链接成功，RUN=0（done payload == 1116）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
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
    const x = g + 5; // seg0 def x=5
    z_call leafA(); // g: 1 → 11
    z_call leafB(); // g: 111 → 1111
    return x + g; // 尾段 use x（跨 2 z_call 存活）：5+1111=1116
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
            if (v != 1116) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
