const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// G6: @yield inside a branch plus return after the branch (the official if block interacting with
// computed goto)
z_fn worker(flag: bool) u32 {
    var r: u32 = 0;
    if (flag) {
        _ = @yield();
        r = 11;
    } else {
        _ = @yield();
        r = 22;
    }
    return r;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{true});
    // One suspension; drive exactly to completion (the original second resume re-drove).
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 11) return error.ValueMismatch;
}
