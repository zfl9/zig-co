// Two readers of one directly placed resume value sit in one body: one payload load at the earlier
// reader serves both, so `resume-value-load` reports readers=2 loads=1 and the IR holds one load from the
// `.resuming` payload. A reader the anchor could not reach would keep its own load and report
// load=2, which is the shape the gate refuses.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    const a = v + 1;
    const b = v * 2;
    return a + b;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, 5);
    // v = 5, a = 6, b = 10.
    if (t.state.done != 16) return error.ValueMismatch;
}
