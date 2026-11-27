// comptime value parameters on a zfn -- @spawn fixes them into the instance at creation time
// (comptime_args; no frame slot, no slot ordering); @resume re-entry does not need the comptime
// parameter again (re-entry goes through the instance func, where the parameter is already frozen
// as a constant).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn rep(comptime times: u32, seed: u32) u32 {
    @yield();
    if (times > 1) return seed * times;
    return seed;
}

zfn mixed(comptime T: type, comptime base: T, v: u32) u32 {
    @yield();
    return base + v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, rep, .{ 3, 5 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 15) return error.ComptimeValueMismatch;
    // A mixed shape: comptime type + comptime value + runtime value on the same fn
    const t2 = try @spawn(alloc, mixed, .{ u8, 100, 55 });
    defer t2.free(alloc);
    while (t2.state == .yielded) @resume(t2, {});
    if (t2.state.done != 155) return error.MixedComptimeMismatch;
}
