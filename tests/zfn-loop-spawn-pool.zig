// 【R2 转正】z_fn 内循环 @spawn 子任务（任务池模式）——
// 循环 spawn N 个 leaf、逐个 resume、聚合结果。曾随循环+调用 bug 崩溃，
// 修复后 PASS。sum = (1+2+3+4)*10 = 100。

const std = @import("std");

z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}

z_fn mid(gpa: std.mem.Allocator, n: u32) !u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const rt = try @spawn(gpa, leaf, .{i + 1});
        while (@resume(rt) != 1) {}
        sum += rt.result;
    }
    return sum;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ gpa, 4 });
    while (@resume(rt) != 1) {}
    // sum = (1+2+3+4)*10 = 100
    const got: u32 = try rt.result;
    if (got != 100) std.debug.panic("sum want 100, got {d}", .{got});
    std.debug.print("ok: {d}\n", .{got});
}
