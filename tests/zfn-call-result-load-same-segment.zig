// Two readers of one call result run in the segment the callee wrote it in: the caller-side alloca
// is the storage, the callee fills it through the result pointer before the caller resumes, and one
// load at the earlier reader serves both.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // r = 7, a = 8, b = 14.
    if (t.state.done != 22) return error.ValueMismatch;
}
