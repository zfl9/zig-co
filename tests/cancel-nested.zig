const std = @import("std");
// 嵌套取消传播:leaf2 内 @task() 返回 *root* 帧(A 帧,非 leaf2/leaf 帧);
// leaf/a 的 z_call 结果链检查 root.canceled——取消时提前完成(不执行 z_call 后代码)
z_fn leaf2() u32 {
    @yield();
    const me = @task(); // = A 帧
    std.debug.print("leaf2 task={*} ", .{me});
    return 5;
}
z_fn leaf() u32 {
    @yield();
    const r = z_call leaf2(); // 取消时:leaf2 完成后 leaf 检查 A.canceled → 提前完成
    std.debug.print("leaf-after ", .{}); // 取消时不打印
    return r + 1;
}
z_fn a() u32 {
    const r = z_call leaf(); // 取消时:leaf 完成后 a 检查 A.canceled → 提前完成
    std.debug.print("a-after ", .{}); // 取消时不打印
    return r + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, a, .{});
    // @spawn 消费 a 的首次挂起(leaf 的 @yield 在 a 首跑内被 z_call 循环消费)
    // s1: leaf 重跑 → z_call leaf2 构造 → leaf2 首跑 @yield 挂起
    // s2: leaf2 重跑完成 → leaf 取消检查(取消)→ a 取消检查(取消)→ 完成
    // s3: 已完成
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    const s3 = @resume(rt);
    std.debug.print("t:{d}{d}{d}\n", .{ s1, s2, s3 });
    if (s2 != 1) @panic("nested cancel should complete by second resume");
    if (s3 != 1) @panic("ldone broken");
}
