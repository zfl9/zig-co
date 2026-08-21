const std = @import("std");
// @cancel: 协作式取消(ztask 语义——任务自己观察 canceled 标志)
z_fn worker() u32 {
    @yield();
    if (@task().canceled) {
        std.debug.print("cancelled ", .{});
        return 0;
    }
    return 42;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    @cancel(rt);               // 挂起期间取消(ztask: cancel 置标志)
    const s1 = @resume(rt);    // 恢复:看到 canceled → 提前返回 0
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 0) @panic("value mismatch");
}
