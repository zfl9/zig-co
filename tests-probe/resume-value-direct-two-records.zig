// The same two ordered readers as `resume-value-call-two-records.zig`, with the value direct: the
// loads come from the `.resuming` payload and each reader gets its own, so the pre-opt IR holds two
// payload loads where the framed gear spends one slot load. Direct reads are not grouped -- the
// payload is rewritten by every dispatch, and two readers with no order between them (`if` arms)
// have no anchor that reaches both; that anchor question is the dominance rule this pass does not
// implement.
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
