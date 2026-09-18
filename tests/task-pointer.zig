const std = @import("std");
// @task(): the root frame pointer (ztask's z_current -- the whole execution chain shares the root frame;
// even inside a nested leaf it returns the root, not its own child frame)
var seen_leaf: usize = 0;
var seen_parent: usize = 0;
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    const me = @task();
    seen_leaf = @intFromPtr(me);
    std.debug.print("leaf zself={*}\n", .{me});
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
    // One suspension (leaf's yield); drive exactly to completion (re-driving done
    // is UB, so the original second resume is inexpressible).
    while (rt.state == .yielded) @resume(rt, .{});
    const expect = @intFromPtr(rt);
    if (seen_leaf != expect) return error.LeafTaskMustBeRoot;
    if (seen_parent != expect) return error.ParentTaskMustBeRoot;
    if (rt.state.done != 42) return error.Want42;
}
