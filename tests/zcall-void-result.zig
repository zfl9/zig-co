const std = @import("std");
// void 返回值 z_call 作为语句(无结果绑定, 与 zcall-discard 的 u32 丢弃对照)
z_fn leaf() void {
    @yield();
    std.debug.print("L", .{});
}
z_fn worker() u32 {
    z_call leaf();
    @yield();
    std.debug.print("W", .{});
    return 3;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt); // leaf 挂起
    const s2 = @resume(rt); // leaf 完成打印 L; worker 挂起
    const s3 = @resume(rt); // worker 完成打印 W
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 3) @panic("value mismatch");
}
