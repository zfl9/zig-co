const std = @import("std");
// `_ = z_call leaf()` 丢弃结果(常规调用一致——ztask 的 z_ignore_result 不需要)
z_fn leaf() u32 {
    @yield();
    return 42;
}
z_fn worker() u32 {
    _ = z_call leaf(); // 丢弃
    std.debug.print("ignored ", .{});
    return 9;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 9) @panic("discard path must still return worker's own value");
    if (s1 != 1 or s2 != 1) @panic("single leaf yield should finish on first resume + ldone");
}
