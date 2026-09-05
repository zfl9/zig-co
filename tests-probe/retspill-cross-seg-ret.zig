// ret 值跨段放行：seg0 def x 作 comp 返回值（跨 2 z_call 存活 → 链尾帧 load）。
// x=g+5=5；leafA 尾 g=11；leafB(100) 尾 g=1111；return x → done payload=5。
// 期望：链接成功，RUN=0。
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
    const x = g + 5; // seg0 def x=5，return 跨段 use
    z_call leafA(); // g: 1 → 11
    z_call leafB(100); // g: 111 → 1111
    return x; // 5（链尾帧槽 load）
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
            if (v != 5) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
