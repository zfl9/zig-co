const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: three nesting levels. The innermost arm suspends, and values from BOTH outer
// prefixes are read after the innermost container (outer def via the middle arm, middle def
// via the same body as the container) plus one in-arm read of the middle def. Expect 8.
z_fn probe(src: *const [4]u32, a: u32, b: u32, c: u32) u32 {
    var sum: u32 = 0;
    if (a == 1) {
        const x = src[0]; // outer arm prefix def
        if (b == 1) {
            const y = x + src[1]; // middle arm prefix def (reads the outer def)
            if (c == 1) {
                _ = @yield();
                sum += y; // in-arm read: needs the middle def on the resume road
            }
            sum += y; // middle-arm read past the innermost container
            sum += x; // middle-arm read of the outer def past that container
        }
        sum += x; // outer-arm read past the middle container
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    var src = [_]u32{ 1, 2, 3, 4 };
    const rt = try @spawn(gpa.allocator(), probe, .{ &src, @as(u32, 1), @as(u32, 1), @as(u32, 1) });
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 8) {
        std.debug.print("FAIL region-nested-3level: got {d}\n", .{rt.state.done});
        return error.Want8;
    }
    std.debug.print("ok region-nested-3level: {d}\n", .{rt.state.done});
}
