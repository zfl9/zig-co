// The same two ordered readers as `resume-value-call-two-records.zig`, with the value direct: the
// loads come from the `.resuming` payload and sit at the earlier reader, so one load serves both
// (`resume-value-load ... readers=2 loads=1 anchor_kind=body_first`). The direct half takes the same
// grouping the framed value does; `resume-value-direct-if-arms.zig` is the shape where the two
// readers are in different bodies and each keeps a load.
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
