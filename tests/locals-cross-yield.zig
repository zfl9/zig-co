const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn callee() u32 {
    @yield();
    return 5;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn caller() u32 {
    var x: u32 = 1; // explicit type -> frame locals slot
    const a = zcall callee();
    x += a; // used across a suspend point (a frame slot should work)
    _ = zcall yield_leaf();
    return x;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, caller, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 6) return error.ValueMismatch;
}
