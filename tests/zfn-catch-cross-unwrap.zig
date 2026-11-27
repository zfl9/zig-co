const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Combined: a const binding of a catch-unwrapped error-union zcall result plus a cross-suspend use.
// V62 used to reject it gracefully (a catch block containing a zcall -> the dependency re-analysis
// mechanism could not cover a block result crossing segments).
// Under the double-pointer/slot mechanism the semantics hold naturally (the zcall result
// travels through the result slot and the replay path):
// chef(5) -> maybe(105) yields, then returns error.TooBig -> catch 7 -> b=7 survives across @yield.
zfn maybe(id: u32) anyerror!u32 {
    _ = @yield();
    if (id > 10) return error.TooBig;
    return id * 2;
}

// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn chef(n: u32) u32 {
    const b = zcall maybe(n + 100) catch 7;
    _ = zcall yield_leaf();
    return b;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, chef, .{5});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 7) return error.Want7;
    std.debug.print("OK\n", .{});
}
