const std = @import("std");
// 边界: return 表达式内直接 z_call(非 const 绑定, 之后无挂起)
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    return z_call leaf(5) + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
    if (rt.result != 51) @panic("want leaf(5)*10+1=51");
    if (s1 != 1 or s2 != 1) @panic("should finish on first resume + ldone");
}
