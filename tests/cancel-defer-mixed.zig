const std = @import("std");
// 取消传播 + defer 交错: 挂起期间取消 → z_call 恢复后检查 canceled →
// 提前完成(取消路径 = done 尾, defer 在完成路径执行)
z_fn leaf() u32 {
    @yield();
    return 7;
}
z_fn worker() u32 {
    defer std.debug.print("d1 ", .{});
    const r = z_call leaf();
    defer std.debug.print("d2 ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    var sig = @resume(rt);
    while (sig != 1) sig = @resume(rt); // 取消路径收敛到 done
    if (@resume(rt) != 1) @panic("ldone broken");
}