// Probe: a zero-bit parameter in the middle keeps the earlier parameter correct and shifts the
// later one. Expected: run clean with done = 307. Current tree: RUNFAIL (done = 300).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn middle(a: u32, e: Empty, b: u32) u32 {
    _ = @yield();
    _ = e;
    return a * 100 + b;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, middle, .{ 3, Empty{}, 7 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 307) return error.Want307;
}
