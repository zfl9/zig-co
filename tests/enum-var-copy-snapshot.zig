const std = @import("std");
// V71 转正：enum 值复制 const 绑定跨挂起（const v: Color = c），c 挂起前
// 改写 .blue——快照语义：v = 定义时刻 green(1)（1002）。该形态 AstGen
// 无 validate_const（显式类型 const local = alloc+make_ptr_const）——
// V71 zUserStoreBetween 写目标根过滤（写 c 不再误杀读 v）+ alloc_tys
// interned 登记修复，帧槽提升直接承载。

// V69 探针转正：enum 值复制 const 绑定跨挂起（var c 的值复制给 const v）
// —— 期望编译期拒绝（enum 未 spill 到显式类型帧槽时链根为通用栈 local，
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
    const expected: u32 = 1002;
    if (rt.result != expected) {
        std.debug.print("FAIL enum-var-copy-snapshot: got {d} want 1002\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-var-copy-snapshot: {d}\n", .{rt.result});
}
