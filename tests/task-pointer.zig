const std = @import("std");
const Heap = @import("lib/Heap.zig");
// @task(): the root frame pointer (the C++ prototype's z_current -- the whole execution chain shares the root frame;
// even inside a nested leaf it returns the root, not its own child frame)
var seen_leaf: usize = 0;
var seen_parent: usize = 0;
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf(v: u32) u32 {
    @yield();
    const me = @task();
    seen_leaf = @intFromPtr(me);
    std.debug.print("leaf zself={*}\n", .{me});
    return v + 1;
}
zfn caller() u32 {
    const r = zcall leaf(41);
    const me = @task();
    seen_parent = @intFromPtr(me);
    std.debug.print("caller zself={*} result={d}\n", .{ me, r });
    return r;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    // One suspension (leaf's yield); drive exactly to completion (re-driving done
    // is UB, so the original second resume is inexpressible).
    while (task.state == .yielded) @resume(task, {});
    const expect = @intFromPtr(task);
    if (seen_leaf != expect) return error.LeafTaskMustBeRoot;
    if (seen_parent != expect) return error.ParentTaskMustBeRoot;
    if (task.state.done != 42) return error.Want42;
}
