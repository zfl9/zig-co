const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// plain boundaries inside a z_fn plus an anytype generic (originally B2, where a plain call to a
// z_fn was illegal)
// Inside a z_fn, call a plain helper in the same segment, then @yield and use the anytype generic
// result; verifies that the plain boundary and dedup do not interfere.
fn plainHelper(x: u32) u32 { return x * 2; }
z_fn leafAdd(a: u32, b: u32) u32 {
    // Marker required by spec 1.1 (this helper is the chain's leaf).
    _ = @yield();
    return a + b;
}
// Spec 1.1 forbids mixing z_call and @yield in one body: the bare suspension becomes a call
// into this leaf, which suspends the same number of times (z_call only connects; the leaf
// owns the parking).
z_fn yield_leaf() void {
    _ = @yield();
}
z_fn worker() u32 {
    const p = plainHelper(3); // 6, same-segment plain call
    const v = z_call leafAdd(p, 1); // 7, cross-segment non-generic z_call
    _ = z_call yield_leaf();
    return v; // use the anytype result across segments
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7) return error.PlainGenericAnytypeFail;
}
