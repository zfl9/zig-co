// Two resume values, one reader: the `add` sits in the second yield's continuation segment and behind
// the first yield, so the first value takes the frame gear (one save at its continuation, one load
// anchored there, reported by `resume-value-load` with `anchor_kind=continuation`) and the second stays
// direct. The decision is per yield, not per reader.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    const v2: u32 = @yield();
    return v + v2;
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 40);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 2);
    if (t.state.done != 42) return error.ValueMismatch;
}
