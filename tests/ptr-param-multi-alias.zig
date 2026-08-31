// 【R3 转正】多指针参数 + 别名（同一目标）跨挂起——
// 交换 3/5→5/3；别名 +1/+10→11。

const std = @import("std");

z_fn swap(a: *u32, b: *u32) u32 {
    @yield();
    const t = a.*;
    a.* = b.*;
    b.* = t;
    return a.* + b.*;
}

z_fn same_target(p1: *u32, p2: *u32) u32 {
    @yield();
    p1.* += 1;
    p2.* += 10;  // 别名：同一目标
    return p1.*;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();

    // 双指针交换
    var x: u32 = 3;
    var y: u32 = 5;
    const r1 = try @spawn(gpa, swap, .{ &x, &y });
    while (@resume(r1) != 1) {}
    if (x != 5 or y != 3 or r1.result != 8) {
        std.debug.panic("swap want x=5 y=3 sum=8, got x={d} y={d} r={d}", .{ x, y, r1.result });
    }

    // 同目标别名
    var z: u32 = 0;
    const r2 = try @spawn(gpa, same_target, .{ &z, &z });
    while (@resume(r2) != 1) {}
    if (z != 11 or r2.result != 11) {
        std.debug.panic("alias want z=11, got z={d} r={d}", .{ z, r2.result });
    }

    std.debug.print("ok: multi-ptr + alias\n", .{});
}
