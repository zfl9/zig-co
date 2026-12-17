// A discarded runtime-bit zcall result has no laid-down reader. The site still receives a valid
// typed result pointer into the shared entry-zone .stack alloca, aligned for the result type;
// no read-back load is emitted. Expect worker's own result (11).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn produce(v: u64) u64 {
    @yield();
    return v * 3;
}

zfn worker() u32 {
    _ = zcall produce(7);
    return 11;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), worker, .{});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 11) return error.BadResult;
}
