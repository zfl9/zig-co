// Two readers of one zcall result in the same segment. The callee writes the result before the
// caller resumes, so both reads use the same slot and one load at the earlier reader serves them
// (`call-result-placement stack=1`; `call-result-load readers=2 loads=1 body_first`).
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
    const a = r + 1;
    const b = r * 2;
    return a + b;
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state.done != 22) return error.ValueMismatch;
}
