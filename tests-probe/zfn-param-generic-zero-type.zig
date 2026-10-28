// Probe: the natural generic wrapper, explicitly instantiated with a zero-bit type. Both the
// @spawn path and the z_call path must return the trailing runtime argument.
// Expected: run clean with done = 10 and z_call done = 20.
// Current tree: RUNFAIL (both read 0).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Empty = struct {};

z_fn pack(comptime T: type, v: T, fallback: u32) u32 {
    _ = v;
    _ = @yield();
    return fallback;
}

z_fn caller() u32 {
    return z_call pack(Empty, Empty{}, 20);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa.allocator();

    const t1 = try @spawn(a, pack, .{ Empty, Empty{}, 10 });
    while (t1.state == .yielded) @resume(t1, .{});
    if (t1.state.done != 10) return error.Want10;

    const t2 = try @spawn(a, caller, .{});
    while (t2.state == .yielded) @resume(t2, .{});
    if (t2.state.done != 20) return error.Want20;
}
