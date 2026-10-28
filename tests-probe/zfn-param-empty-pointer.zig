// Probe: the zero-bit parameter shift turns a following pointer into an uninitialised value.
// Expected: run clean with done = 77. Current tree: RUNFAIL (null dereference).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn deref(e: Empty, p: *u32) u32 {
    _ = @yield();
    _ = e;
    return p.*;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();
    var value: u32 = 77;
    const t = try @spawn(a, deref, .{ Empty{}, &value });
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 77) return error.Want77;
}
