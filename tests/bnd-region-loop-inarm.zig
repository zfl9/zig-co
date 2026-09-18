const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// Probe: for-desugar loop, the capture (a loop-body prefix def) read on BOTH roads of a
// suspend nested one container deeper: in-arm after the resume label, and past the container
// that holds the suspend. Expect 8.
z_fn probe() u32 {
    const a = [_]u32{ 1, 2, 3 };
    var sum: u32 = 0;
    for (a) |x| {
        if (x == 2) {
            _ = @yield();
            sum += x; // in-arm read of the loop-body prefix def
        }
        sum += x; // read past the container (the increment follows this body)
    }
    return sum;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), probe, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 8) {
        std.debug.print("FAIL region-loop-inarm: got {d}\n", .{rt.state.done});
        return error.Want8;
    }
    std.debug.print("ok region-loop-inarm: {d}\n", .{rt.state.done});
}
