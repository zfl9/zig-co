// Two reads of one framed resume value with a further `@yield` between them: the resumed drive
// enters at the continuation, so the first read's load never runs on the second read's path. Each
// read keeps its own load.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    const v: u32 = @yield();
    _ = @yield();
    const a = v + 1;
    _ = @yield();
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
    if (t.state != .yielded) return error.NotYieldedThird;
    @resume(t, 0);
    if (t.state.done != 124) return error.ValueMismatch;
}
