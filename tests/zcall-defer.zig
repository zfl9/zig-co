const std = @import("std");
// defer 与多 z_call 交错(用户场景):
//   defer 注册 = 编译期展开在 return 路径(逆序);挂起(跳 lexit)绕过
//   defer——resume 后继续,最终 return 时 d3 d2 d1 逆序执行。
//   a 用 var(显式类型 → 帧槽提升)跨后续挂起点;const 跨挂起暂不支持
//   (变量按需 spill 待办——编译器 abort)。
z_fn leaf(v: u32) u32 {
    @yield();
    return v * 10;
}
z_fn worker() u32 {
    defer std.debug.print("d1 ", .{});
    var a: u32 = z_call leaf(1);   // 挂起点 1(leaf 首次挂起被 @spawn 消费)
    _ = &a;
    defer std.debug.print("d2 ", .{});
    const b = z_call leaf(2);      // 挂起点 2;b 不跨挂起(直接 return 使用)
    defer std.debug.print("d3 ", .{});
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt);        // leaf(1) 完成 → worker 挂起在 leaf(2)
    const s2 = @resume(rt);        // leaf(2) 完成 → return → d3 d2 d1
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (rt.result != 30) @panic("want a=10 + b=20 = 30, defers in reverse");
    if (s3 != 1) @panic("should complete by second resume + ldone");
}
