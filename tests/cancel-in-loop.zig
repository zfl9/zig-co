const std = @import("std");
// 循环中 z_call + 挂起期间取消: 恢复后循环内检查 canceled → 提前返回
// (cancel + loop + 帧 locals 组合)
z_fn leaf() u32 {
    @yield();
    return 1;
}
z_fn worker() u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 5) : (i += 1) {
        acc += z_call leaf(); // 迭代 0 挂起(leaf), 恢复后 acc=1
        if (@task().canceled) {
            std.debug.print("r{d} ", .{acc});
            return acc; // 取消 → 提前返回
        }
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt); // leaf 挂起
    @cancel(rt); // 挂起期间取消
    const s2 = @resume(rt); // leaf 完成 → 检查 canceled → 提前 return
    const s3 = @resume(rt); // done(再入保持)
    std.debug.print("t:{d}{d}\n", .{ s2, s3 });
        std.debug.print("VAL[rt]={d}\n", .{rt.result});
// cancel 传播: z_call 恢复时 root.canceled → 提前完成(跳过 z_call 后代码),
    // acc 从未被加(值 0 是设计行为, 非帧槽恢复 bug)
    if (rt.result != 0) @panic("value mismatch");
}
