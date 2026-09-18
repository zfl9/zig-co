// comptime value parameters on a z_fn -- @spawn fixes them into the instance at creation time
// (comptime_args; no frame slot, no slot ordering); @resume re-entry does not need the comptime
// parameter again (re-entry goes through the instance func, where the parameter is already frozen
// as a constant).
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};

z_fn rep(comptime times: u32, seed: u32) u32 {
    _ = @yield();
    if (times > 1) return seed * times;
    return seed;
}

z_fn mixed(comptime T: type, comptime base: T, v: u32) u32 {
    _ = @yield();
    return base + v;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, rep, .{3, 5});
    while (rt.state == .yielded) @resume(rt, .{});
    if (rt.state.done != 15) return error.ComptimeValueMismatch;
    // A mixed shape: comptime type + comptime value + runtime value on the same fn
    const rt2 = try @spawn(alloc, mixed, .{u8, 100, 55});
    while (rt2.state == .yielded) @resume(rt2, .{});
    if (rt2.state.done != 155) return error.MixedComptimeMismatch;
}
