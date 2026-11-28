// The framed gear of a zcall result: a second `zcall` stands between the first result and its only
// reader, so the value takes a `call_result` frame slot -- still written by the callee before the
// caller resumes, which is why one load could serve readers on the far side of that suspension too.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child() u32 {
    _ = @yield();
    return 7;
}

zfn worker() u32 {
    const r = zcall child();
    const s = zcall child();
    return r + s;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state.done != 14) return error.ValueMismatch;
}
