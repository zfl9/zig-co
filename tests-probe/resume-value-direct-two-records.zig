// The same two ordered readers as `resume-value-call-two-records.zig`, with the value direct: the
// loads come from the `.resuming` payload, and one load at the segment's entry serves both
// (`payload-load ... uses=2 loads=1 anchor_kind=segment_entry`). The entry, not the earlier reader,
// is the anchor because a payload read has no order guarantee between its readers -- see
// `resume-value-direct-if-arms.zig`, where the two readers are the two arms of one `if`.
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
    return add(v, v * 2);
}

pub fn main() !void {
    const t = try @spawn(std.heap.page_allocator, worker, .{});
    defer t.free(std.heap.page_allocator);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 14);
    if (t.state.done != 42) return error.ValueMismatch;
}
