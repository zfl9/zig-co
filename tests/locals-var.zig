const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
z_fn child() u32 {
    _ = @yield();
    return 5;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn parent() u32 {
    var x: u32 = 1;
    const a = z_call child();
    x += a; // x is defined in segment 0 and used in interval 1 (crossing)
    _ = z_call yield_leaf(); // suspend point
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, parent, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 6) return error.ValueMismatch;
}
