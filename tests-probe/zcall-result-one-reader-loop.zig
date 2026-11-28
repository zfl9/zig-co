// One reader of a stack call result inside a loop body: same shape as `zdirect-one-reader-loop`, with
// the call-result storage instead of the payload. The reader is the anchor, so the load is inside the
// loop and runs per iteration; the segment entry would run it once per drive-entry.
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
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < 4) : (i += 1) {
        acc +%= r;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{});
    defer t.free(alloc);
    if (t.state != .yielded) return error.NotYielded;
    @resume(t, {});
    // 4 * 7 = 28.
    if (t.state.done != 28) return error.ValueMismatch;
}
