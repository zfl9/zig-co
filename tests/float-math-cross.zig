const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = f64;
    pub const ResumeArg = struct {};
};
z_fn leaf(f: f64) f64 {
    _ = @yield();
    return f / 2;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() f64 {
    var acc: f64 = 1.5;
    acc += z_call leaf(8.0);
    _ = z_call yield_leaf();
    acc *= 2.0;
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (@abs(rt.state.done - 11.0) > 0.001) return error.Want11;
}
