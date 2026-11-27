const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Control: the then branch promotes the local that receives a zcall; the else branch only @yield (a fresh derive, not z_frame_ptr)
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
// The spec's z-element classification forbids mixing zcall and @yield in one body: the bare
// suspension becomes a call into this leaf, which suspends the same number of times (zcall
// only connects; the leaf owns the parking).
zfn yield_leaf() void {
    _ = @yield();
}
zfn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = zcall leaf(1);
    } else {
        _ = zcall yield_leaf();
        r = 22;
    }
    return r;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    defer rt1.free(alloc);
    const rt2 = try @spawn(alloc, worker, .{false});
    defer rt2.free(alloc);
    // Each branch suspends once; drive each exactly to completion (re-driving
    // done is UB; the original extra resumes re-drove).
    while (rt1.state == .yielded) @resume(rt1, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt1.state.done != 10) return error.ValueMismatch1;
    if (rt2.state.done != 22) return error.ValueMismatch2;
}
