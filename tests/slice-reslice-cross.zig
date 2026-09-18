const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// slice local variable across a suspend: element writes, re-slicing (writing the slice value), a len read.
// Expect: 20 (2*10 + buf[2]=0).

z_fn job() u32 {
    var buf: [8]u32 = [_]u32{0} ** 8;
    var sl: []u32 = buf[1..3];
    sl[0] = 5;
    sl = buf[2..4];
    _ = @yield();
    return @as(u32, @intCast(sl.len)) * 10 + sl[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = rt.state.done;
    if (got != 20) {
        std.debug.print("FAIL slice-reslice-cross: got {d} want 20\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok slice-reslice-cross: {d}\n", .{got});
}

