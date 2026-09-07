// locals spill 切片1 对照组：无跨段 def（x 定义在尾段），带参 z_call(1)。
// 验证「无 spill 时带参链正常」——与 comp-spill-pre0-with-arg 对照隔离「x 跨段」变量。
// 数值：leafA 尾 g=11；leafB(100) 尾 g=1111；x=1116；结果 1116。
// 期望：链接成功，RUN=0（done payload == 1116）。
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
    z_call leafB(100); // g: 111 → 1111
    const x = g + 5; // 尾段 def（不跨段）
    return x; // 1116
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 0;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1116) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
