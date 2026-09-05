// zres 统一（marker 走 locals spill）：z_call(0) 非 void 结果跨 2 段 use。
// inner 返回 u32=7；mid 段 z_call leafB 后尾段用 r+1000+g。
// 数值：inner R=7；leafB 尾 g=1111；7+1000+1111=2118。
// 期望：链接成功，RUN=0（done payload == 2118）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn inner() u32 {
    g = g + 1;
    _ = @yield();
    g = g + 10;
    return 7;
}
z_fn leafB(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 1000;
}
z_fn comp() u32 {
    const r = z_call inner(); // seg0 marker，r=7；跨 1 个 z_call 到尾段
    z_call leafB(100); // g: 111 → 1111
    return r + 1000 + g; // 7+1000+1111=2118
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
            if (v != 2118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
