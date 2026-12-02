// The other side of the same question: two records read the value in one segment, so the grouping
// spends one load at the earlier reader for both -- `readers=2 loads=1` with `anchor_kind=body_first`.
// Together with `resume-value-call-same-ref.zig` this separates "one record, two mentions" (one
// reader) from "two records, one segment" (two readers, one shared load).
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

fn add(a: u32, b: u32) u32 {
    return a + b;
}

zfn worker() u32 {
    const v: u32 = @yield();
    _ = @yield();
    return add(v, v * 2);
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 14);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 0);
    if (t.state.done != 42) return error.ValueMismatch;
}
