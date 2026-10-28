// Probe: a single-variant union has a u0 tag (one possible value); it must not enter the frame.
// Expected: run clean with done = 11. Current tree: CRASH (lowerType(.u0_type) unreachable).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const One = union(enum) { only: void };

z_fn headUnion(e: One, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, headUnion, .{ One{ .only = {} }, 10 });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
