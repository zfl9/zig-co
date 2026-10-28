// Probe: a zero-length array is a single value and must not consume a frame slot.
// Expected: run clean with done = 11. Current tree: RUNFAIL (done = 1).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const ZeroArray = [0]u8;

z_fn headArray(a: ZeroArray, x: u32) u32 {
    _ = @yield();
    _ = a;
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, headArray, .{ ZeroArray{}, 10 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
