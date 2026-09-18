const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// `_ = z_call leaf()` discards the result (consistent with an ordinary call -- ztask's
// z_ignore_result is not needed)
z_fn leaf() u32 {
    _ = @yield();
    return 42;
}
z_fn worker() u32 {
    _ = z_call leaf(); // discard
    std.debug.print("ignored ", .{});
    return 9;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    // Single leaf yield finishes on the first resume; re-driving done is UB.
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 9) return error.DiscardMustReturnOwnValue;
}
