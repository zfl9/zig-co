const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: a case-arm prefix def read after a suspend nested one container deeper (both in-arm
// and past the container). Expect 10.
z_fn probe(src: *const [4]u32, tag: u32, flag2: u32) u32 {
    var sum: u32 = 0;
    switch (tag) {
        1 => {
            const x = src[0];
            if (flag2 == 2) {
                _ = @yield();
                sum += x;
            }
            sum += x;
        },
        else => {},
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var src = [_]u32{ 5, 20, 30, 40 };
    const rt = try @spawn(gpa.allocator(), probe, .{ &src, @as(u32, 1), @as(u32, 2) });
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 10) {
        std.debug.print("FAIL region-switch-arm: got {d}\n", .{rt.state.done});
        return error.Want10;
    }
    std.debug.print("ok region-switch-arm: {d}\n", .{rt.state.done});
}
