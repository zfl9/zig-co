const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A zcall result across a double suspend (nested call-result slot): const a first crosses the callee
// zcall (mid) suspend,
// then crosses @yield -- the slot mechanism must reload across multiple segments
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
zfn mid() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker() u32 {
    const a = zcall leaf(3); // suspend 1 (the leaf suspend is consumed by @spawn)
    const m = zcall mid(); // suspend 2 (the mid suspend is consumed)
    _ = zcall yield_leaf(); // suspend 3
    return a + m;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, .{});
        n += 1;
    }
    std.debug.print("n={d}\n", .{n});
    if (task.state.done != 11) return error.Want11;
}
