const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Minimal: z_call inside an if branch, no @yield in the branch, return after the branch
z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        r = z_call leaf(1);
    } else {
        r = z_call leaf(2);
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) return error.ValueMismatch;
}
