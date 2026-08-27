const std = @import("std");
// V69 探针转正：enum 值复制 const 绑定跨挂起（var c 的值复制给 const v）
// —— 期望编译期拒绝（enum 未 lift 到显式类型帧槽时链根为通用栈 local，
// 走通用"local used across a suspend point"拒绝，非快照措辞）。
const Color = enum { red, green, blue };

z_fn job() u32 {
    var c = Color.green;
    const v: Color = c;
    c = .blue;
    @yield();
    return @as(u32, @intFromEnum(v)) * 1000 + @as(u32, @intFromEnum(c));
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
