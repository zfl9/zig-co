// A `zcall` result whose only consumer is a store into a `threadlocal var`: the child writes a
// caller-side slot and the store copies it. Expect: 42.
//
// `threadlocal` storage has a stable address per thread, not per task, and a driver may resume a task
// from a different thread. The instantiation a resumed drive sees is therefore not necessarily the one
// the destination was meant to name, so `storeDestinationSurvivesResume` refuses the shape -- the same
// spelling as `tests/zcall-store-delivery-global-target.zig`, one keyword apart, with the opposite
// answer (`direct=0 stack=1`).
//
// The count line is the pin, in `check-placement-reach.py`: the value assertion passes under either
// answer, so only the placement distinguishes them.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

threadlocal var g: u32 = 0;

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_threadlocal() u32 {
    g = zcall idx(42);
    return g;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_threadlocal, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (g != 42) return error.BadStore;
}
