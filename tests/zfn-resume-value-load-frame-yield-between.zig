// Two reads of one framed resume value with a further `@yield` between them. The first read runs in
// the save's segment and uses the save's payload load; the second read is past the next suspension,
// so it keeps the slot load the save filled.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    _ = v + 1;
    _ = @yield();
    return v * 2;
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
    // v = 41, first read is discarded, second read returns 82.
    if (t.state.done != 82) return error.ValueMismatch;
}
