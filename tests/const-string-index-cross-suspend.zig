const std = @import("std");
pub const ztask_meta = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// const string element read across a suspend: 'h'=104 from constant-section data; two reads agree at 104104.
z_fn job() u32 {
    const s = "hello";
    const v = s[0];
    _ = @yield();
    // The post-return check in main covers this same value; no second assert needed.
    const result = @as(u32, v) * 1000 + @as(u32, s[0]);
    return result;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 104104) return error.WrongResult;
}
