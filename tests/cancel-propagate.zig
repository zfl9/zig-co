const std = @import("std");
// z_call 取消传播(ztask: `if (z_current()->is_canceled()) z__do_return()`):
// 子任务完成后,父检查 *root* 帧的 canceled;被取消则提前完成,
// 不执行 z_call 后的代码
z_fn leaf() u32 {
    @yield();
    return 7;
}
z_fn worker() u32 {
    const r = z_call leaf(); // leaf 挂起 → worker 挂起
    // 取消时不打印(提前完成)
    std.debug.print("no-cancel ", .{});
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    // 场景 A:挂起期间取消 → 传播(worker 提前完成,不打印)
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
}
// 场景 B:不取消 → 正常路径(打印 no-cancel)
pub fn main2() !void {
    var gpa2 = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc2 = gpa2.allocator();
    const rt2 = try @spawn(alloc2, worker, .{});
    const s1 = @resume(rt2);
    const s2 = @resume(rt2);
    std.debug.print("t2:{d}{d}\n", .{ s1, s2 });
    if (rt2.result != 8) @panic("value mismatch");
}
