// A for-loop over an array with a z_call per element, plus a yield_leaf for the bare suspension.
// The element is a loop capture, so the call site's argument is a value computed before the call site
// rather than a formal parameter: the child frame's argument slot is what carries it to the call
// on the far side of the continuation label. Expect sum(2*{1,2,3,4}) = 20.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    const arr = [_]u32{ 1, 2, 3, 4 };
    var acc: u32 = 0;
    for (arr) |x| {
        acc += z_call leaf(x);
        _ = z_call yield_leaf();
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 20) return error.Want20;
}
