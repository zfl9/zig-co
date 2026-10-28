// Probe: the z_call child-frame path has the same zero-bit parameter shift as @spawn.
// Expected: run clean with done = 11. Current tree: RUNFAIL (done = 1) -- see docs/open-issues.md.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn headEmpty(e: Empty, x: u32) u32 {
    _ = @yield();
    _ = e;
    return x + 1;
}

z_fn caller() u32 {
    return z_call headEmpty(Empty{}, 10);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    const t = try @spawn(a, caller, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 11) return error.Want11;
}
