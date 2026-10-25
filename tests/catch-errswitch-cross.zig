// A cross-suspend error-union value fed to a `switch` over the error set: the payload of the
// chosen prong is read after the suspend, so both the unwrapped payload and the arm's own
// unreachable tail have to survive the resume edge. Expect 100 + 12 = 112.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const E = error{ TooBig, TooSmall };
z_fn maybe(v: u32) E!u32 {
    _ = @yield();
    if (v > 10) return error.TooBig;
    return v;
}
// The spec's z-element classification forbids mixing z_call and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (z_call
// only connects; the leaf owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker(n: u32) u32 {
    const v = z_call maybe(n) catch |err| switch (err) {
        error.TooBig => 111,
        error.TooSmall => 0,
    };
    _ = z_call yield_leaf();
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{@as(u32, 77)});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 112) return error.Want112;
}
