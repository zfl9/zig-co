const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Control: the then branch promotes a z_call; the else branch only @yield (a fresh derive, not z_frame_ptr)
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = z_call leaf(1);
    } else {
        _ = @yield();
        r = 22;
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt1 = try @spawn(alloc, worker, .{true});
    const rt2 = try @spawn(alloc, worker, .{false});
    // Each branch suspends once; drive each exactly to completion (re-driving
    // done is UB; the original extra resumes re-drove).
    while (rt1.state == .yielded) @resume(rt1, .{});
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt1.state.done != 10) return error.ValueMismatch1;
    if (rt2.state.done != 22) return error.ValueMismatch2;
}
