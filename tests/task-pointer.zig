const std = @import("std");
// @task(): the root frame pointer (ztask's z_current -- the whole execution chain shares the root frame;
// even inside a nested leaf it returns the root, not its own child frame)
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
