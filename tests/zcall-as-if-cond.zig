const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A zcall result as an if condition: the condition expression contains the suspend (the zcall
// itself) and the result value
// is used at the branch decision; the branch contains another @yield -- 2 suspends in total, with
// @spawn consuming the first (the zcall's leaf) -> n=1, sig=1 -> t:11
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(flag: bool) u32 {
    if (zcall leaf(1) != 0 and flag) {
        _ = zcall yield_leaf();
        return 5;
    } else {
        return 6;
    }
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{true});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("t:{d}\n", .{n});
    if (task.state.done != 5) return error.ValueMismatch;
}
