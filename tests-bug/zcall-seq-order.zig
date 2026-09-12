const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// An explicit-type var defined after a z_call and used across a suspend -- the value must be
// correct (frame-slot promotion)
z_fn leaf(x: u32) u32 {
    // Marker required by spec 1.1 (this helper is the chain's leaf).
    _ = @yield();
    return x * 2;
}
z_fn worker() u32 {
    var y: u32 = 0;
    const r = z_call leaf(10);
    y = r + 1;
    _ = @yield();
    return y;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // One suspension (the sync leaf consumes none); drive exactly to completion.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 21) return error.B4aMismatch;
}
// B4 regression pin: the registration order of a var/const defined after a z_call and a cross-suspend chain
