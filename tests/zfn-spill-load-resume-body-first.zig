// Two reads of one framed resume value sit in the same segment: the load belongs at the earlier
// reader and serves both. The resume value save fills the slot at the yield's continuation, so the
// load's anchor is behind the only write the slot ever takes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    // A further suspension between the save and the reads: only then does the resume value need the
    // frame slot the save fills instead of the driver's payload.
    _ = @yield();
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
    if (t.state != .yielded) return error.NotYieldedFirst;
    @resume(t, 41);
    if (t.state != .yielded) return error.NotYieldedSecond;
    @resume(t, 0);
    if (t.state.done != 124) return error.ValueMismatch;
}
