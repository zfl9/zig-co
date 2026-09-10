const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Dynamic index snapshot read across a suspend: arr[i] snapshots 7, writes arr[i]=9, and a fresh
// read after the suspend yields 9;
// expect 7009 (v=7 snapshot *1000 + fresh 9).
z_fn job() u32 {
    var arr = [_]u32{ 5, 6, 7, 8 };
    const i: u32 = 2;
    const v = arr[i];
    arr[i] = 9;
    _ = @yield();
    // The post-return check in main covers this same value; no second assert needed.
    const result = v * 1000 + arr[i];
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 7009) return error.WrongResult;
}
