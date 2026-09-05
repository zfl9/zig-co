// 切片 3：z_call 实参引用跨段 def（seg0 def → z_call(1) 实参）→ frame spill 槽。
// a=g+5 在 z_call(0) 前定义（a=5）；leafA 首驱 g=1 尾 11；
// z_call leafB(a)：首驱 g=11+5=16，尾 1016；return g+5=1021。
// 期望：链接成功，RUN=0（done payload == 1021）。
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
    const a = g + 5; // seg0 def a=5（跨 z_call(0) 存活）
    z_call leafA(); // g: 1 → 11
    z_call leafB(a); // g: 16 → 1016（实参跨段 spill）
    return g + 5; // 1021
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
    if (g != 16) return error.WrongSeg2;
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1021) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
