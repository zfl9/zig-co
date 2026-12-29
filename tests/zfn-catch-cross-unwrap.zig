const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// A const binding of a catch-unwrapped error-union zcall result used across a suspend:
// chef(5) -> maybe(105) yields, then returns error.TooBig -> catch 7 -> b = 7 survives across the
// yield.
zfn maybe(id: u32) anyerror!u32 {
    @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    @yield();
}
zfn chef(n: u32) u32 {
    const b = zcall maybe(n + 100) catch 7;
    _ = zcall yield_leaf();
    return b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, chef, .{5});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 7) return error.Want7;
    std.debug.print("OK\n", .{});
}
