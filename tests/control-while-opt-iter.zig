// A `while (it) |cur|` optional-capture loop whose iterator is the result of a zcall, so the
// capture crosses the suspend and is also written back into the loop variable; the next round's
// call argument is then a value defined in the previous segment. Expect 5 hops (0->1->2->3->4,
// then the null branch).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn step(v: u32) u32 {
    @yield();
    return v + 1;
}
zfn worker() u32 {
    var it: ?u32 = 0;
    var hops: u32 = 0;
    while (it) |cur| {
        hops += 1;
        it = if (cur >= 4) null else zcall step(cur);
    }
    return hops;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 5) return error.Want5;
}
