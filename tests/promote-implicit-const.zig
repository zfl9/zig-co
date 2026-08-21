const std = @import("std");
// 隐式类型 const:z_call 结果跨挂起（无 .as 包装，使用处直接引用 z_call 指令）
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    const a = z_call leaf(1);
    const b = z_call leaf(2);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 30) @panic("value mismatch");
}
