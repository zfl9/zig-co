// locals spill 切片1：seg0(pre0) def x 跨 2 个 z_call ＋ 带参 z_call(1) 组合。
// 与 loc1b 差：leafB 带 v:u32 参（实参 100 常量）——曾致 spawn 展开失败
// （z_spawn marker 残留 TODO，expandSpawnOne decode 区 return false）。
// 数值：x=5；leafA 尾 g=11；leafB(100) 首 111 → 尾 1111；5+22+1111=1138。
// 期望：链接成功，RUN=0（done payload == 1138）。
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
    const x = g + 5; // seg0 def x=5
    z_call leafA(); // g: 1 → 11
    z_call leafB(100); // g: 111 → 1111
    const y = g * 2; // 尾段 def y=2222（不跨段）
    return x + y + g; // x 跨段 use：5+2222+1111=3338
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
            if (v != 3338) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
