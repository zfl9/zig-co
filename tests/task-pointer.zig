const std = @import("std");
// @task(): root 帧指针(ztask 的 z_current——整条执行链共享 root 帧;
// 嵌套 leaf 里也返回 root,不是自己的子帧)
var seen_leaf: usize = 0;
var seen_parent: usize = 0;
z_fn leaf(v: u32) u32 {
    @yield();
    const me = @task();
    seen_leaf = @intFromPtr(me);
    std.debug.print("leaf zself={*} idx={d}\n", .{ me, me.index });
    return v + 1;
}
z_fn parent() u32 {
    const r = z_call leaf(41);
    const me = @task();
    seen_parent = @intFromPtr(me);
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
    const expect = @intFromPtr(rt);
    if (seen_leaf != expect) @panic("@task() in nested leaf must be the root frame");
    if (seen_parent != expect) @panic("@task() in worker must be the root frame");
    if (rt.result != 42) @panic("want leaf(41)+1=42");
    if (s1 != 1 or s2 != 1) @panic("chain should complete on first resume + ldone");
}
