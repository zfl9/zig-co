const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Stress: five `@yield` events alternating with five `zcall` events (a deep frame chain plus
// multiple child slots). `s` is passed to `leaf(s) = s + 1`, so it grows 0 -> 1 -> 3 -> 7 -> 15 ->
// 31.
zfn leaf(x: u32) u32 {
    // Z instruction required of a zfn body (this helper is the chain's leaf).
    @yield();
    return x + 1;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn worker() u32 {
    var s: u32 = 0;
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    s += zcall leaf(s);
    _ = zcall yield_leaf();
    return s;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), worker, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 31) return error.StressMixFail;
    std.debug.print("ok stress-yield-zcall-mix: 31\n", .{});
}
