// The same shape for a stack call result: one reader in a loop body, grouped to the loop's preheader
// (one per loop entry). The drive that resumes the caller enters at the call's continuation, and
// every drive root that reaches the container stands before it -- what the preheader guard proves.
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
