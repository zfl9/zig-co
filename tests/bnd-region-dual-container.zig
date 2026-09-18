const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: one outer arm def read past TWO sibling containers, each holding its own suspend.
// Each container needs its own store (the def precedes both) and its own continuation load.
// Expect 10.
z_fn probe(src: *const [4]u32, a: u32, b: u32, c: u32) u32 {
    var sum: u32 = 0;
    if (a == 1) {
        const x = src[0];
        if (b == 1) {
            _ = @yield();
        }
        sum += x;
        if (c == 1) {
            _ = @yield();
        }
        sum += x;
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var src = [_]u32{ 5, 20, 30, 40 };
    const rt = try @spawn(gpa.allocator(), probe, .{ &src, @as(u32, 1), @as(u32, 1), @as(u32, 1) });
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) {
        std.debug.print("FAIL region-dual-container: got {d}\n", .{rt.state.done});
        return error.Want10;
    }
    std.debug.print("ok region-dual-container: {d}\n", .{rt.state.done});
}
