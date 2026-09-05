// 深度嵌套非 void R：outer comp u32 → z_call inner comp u32（inner 自含 z_call）。
// inner：z_call leafA() 后 return 7；outer：r=z_call inner() 跨 1 个 z_call 到尾段。
// g 轨迹：leafA 首 1 → 尾 11；leafB(100) 首 111 → 尾 1111；done = 7+1111=1118。
// 期望：链接成功，RUN=0（done payload == 1118）。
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
z_fn inner() u32 {
    z_call leafA(); // g: 1 → 11
    return 7;
}
z_fn comp() u32 {
    const r = z_call inner(); // r=7；跨 z_call(1) 到尾段（spill）
    z_call leafB(100); // g: 111 → 1111
    return r + g; // 7+1111=1118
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
            if (v != 1118) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
