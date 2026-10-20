const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Boundary: two z_calls in a single expression (const x = z_call f(1) + z_call g(2))
z_fn f(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn g(v: u32) u32 {
    _ = @yield();
    return v + 100;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    const x = z_call f(1) + z_call g(2);
    _ = z_call yield_leaf();
    return x;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Three suspensions; drive exactly to completion (signals are gone).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 112) return error.ValueMismatch;
}
