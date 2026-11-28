// A second `zcall` stands between a call result and its two readers, so the result takes a
// `call_result` frame slot: the reads cross a suspension, and the grouping rule that serves a
// spilled register value serves them -- one load at the earliest reader of the body they share.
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
    const s = zcall child();
    const a = r + 1;
    const b = r * 2;
    return a + b + s;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // r = 7, s = 7, a = 8, b = 14.
    if (t.state.done != 29) return error.ValueMismatch;
}
