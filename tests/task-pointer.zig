const std = @import("std");
// @task(): root 帧指针(ztask 的 z_current——整条执行链共享 root 帧;
// 嵌套 leaf 里也返回 root,不是自己的子帧)
z_fn leaf(v: u32) u32 {
    @yield();
    const me = @task();
    // me = root 帧(main 的 rt)——前缀字段(root/canceled/index)跨帧类型 offset 固定
    std.debug.print("leaf zself={*} idx={d}\n", .{ me, me.index });
    return v + 1;
}
z_fn parent() u32 {
    const r = z_call leaf(41);
    const me = @task();
    // parent 是子帧;@task() 仍返回 root 帧(main 的 rt)
    std.debug.print("parent zself={*} result={d}\n", .{ me, r });
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
}
