const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// comptime constant local across a suspend: a comptime value occupies no frame slot and has no
// snapshot problem; expect 5.
z_fn job() u32 {
    const val: u32 = comptime 5;
    _ = @yield();
    // The post-return check in main covers this same value; no second assert needed.
    const result = val;
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 5) return error.WrongResult;
}
